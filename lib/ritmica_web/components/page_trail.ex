defmodule RitmicaWeb.PageTrail do
  @moduledoc """
  Carry recent cursor boundaries through a reload without putting filter values
  in the proof. Old links without a proof still use the scoped domain query.
  """
  alias RitmicaWeb.Endpoint
  @salt "registry page v1"
  @keys ~w(cursor after before before_delivery before_wait)

  def reset(socket) do
    keys = @keys ++ ~w(page_ref page history_page entries_page wait_page)
    trail = %{actor: socket.assigns.actor, previous: %{}, current: %{}}
    Phoenix.Component.assign(socket, params: Map.drop(socket.assigns.params, keys), trail: trail)
  end

  def read(params, uri, actor) do
    {proof, params} = Map.pop(params, "page_ref")
    context = %{actor: actor, previous: %{}, current: %{}}

    if proof do
      hash = fingerprint(uri, actor)

      case is_binary(proof) && byte_size(proof) <= 2500 &&
             Phoenix.Token.verify(Endpoint, @salt, proof, max_age: 30 * 86400) do
        {:ok, {^hash, current, previous}} ->
          {Map.put(params, "page_ref", proof), %{context | previous: previous, current: current}}

        _ ->
          {Map.drop(params, @keys), context}
      end
    else
      {params, context}
    end
  end

  def link(url, nil, _, _), do: url

  def link(url, context, known, n) do
    # Keep URLs bounded even for long feeds. Never include rows or user text.
    previous = Map.take(known, Enum.to_list(max(1, n - 10)..(n - 1)))
    payload = {fingerprint(url, context.actor), known[n], previous}
    day = div(System.system_time(:second), 86400) * 86400
    proof = Phoenix.Token.sign(Endpoint, @salt, payload, signed_at: day)
    uri = URI.parse(url)
    params = URI.decode_query(uri.query) |> Map.put("page_ref", proof)
    URI.to_string(%{uri | query: URI.encode_query(params)})
  end

  defp fingerprint(uri, actor) do
    %{path: path, query: query} = URI.parse(uri)

    # Opening an overlay must not invalidate the background list's signed cursor.
    overlay =
      cond do
        String.ends_with?(path, "/operations/clients") ->
          ~w(client tab entries_page)

        String.ends_with?(path, ["/finance/passes", "/finance/certificates"]) ->
          ~w(detail tab history_page op)

        true ->
          []
      end

    params =
      URI.decode_query(query || "")
      |> Map.drop(["page_ref", "record" | overlay])
      |> URI.encode_query()

    :crypto.hash(:sha256, [to_string(actor), path, "?", params])
  end
end
