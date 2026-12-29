defmodule RitmicaWeb.DrawerPaths do
  @moduledoc false

  def path(base, kind, id, extra \\ %{}) do
    uri = URI.parse(base)

    overlay = Map.merge(%{"record" => to_string(id), "record_kind" => to_string(kind)}, extra)

    original =
      Enum.reject(URI.query_decoder(uri.query || ""), fn {key, _} ->
        Map.has_key?(overlay, key)
      end)

    query = URI.encode_query(original ++ Enum.reject(overlay, fn {_, value} -> is_nil(value) end))

    URI.to_string(%{uri | query: query})
  end

  def after_save(base, id, params) do
    if id,
      do: path(base, :visit, id, visit_context(params)),
      else: visit_return(base, params)
  end

  def visit_context(params),
    do:
      Map.take(
        params,
        ~w(record_focus parent_session parent_kind parent_focus people_page people_sort)
      )

  def visit_return(base, %{"parent_kind" => kind, "parent_session" => id} = params)
      when kind in ["group", "personal"],
      do:
        path(
          base,
          kind,
          id,
          Map.put(
            Map.take(params, ~w(people_page people_sort)),
            "record_focus",
            params["parent_focus"]
          )
        )

  def visit_return(base, _), do: base
end
