defmodule RitmicaWeb.PublicFormRequest do
  @moduledoc false
  import Phoenix.Controller, only: [json: 2]
  import Plug.Conn

  alias Ritmica.Publication

  def serve(conn, params, fun, reply \\ &response/2) do
    conn = private_headers(conn)

    with {:ok, slug} <- slug(conn, params) do
      case Publication.with_form(slug, fn _, _, content ->
             origin = effective_origin(conn, slug)

             with :ok <- Publication.allow_display(content, "page", origin) do
               {:ok, {content["origins"], origin}}
             end
           end) do
        {:ok, {origins, origin}} ->
          conn =
            conn
            |> put_resp_header(
              "content-security-policy",
              "frame-ancestors 'self'" <> Enum.map_join(origins, "", &(" " <> &1))
            )
            |> put_resp_header("vary", "Accept, Origin")
            |> cors(origin)

          fun.(conn, {slug, origin})

        error ->
          reply.(conn, error)
      end
    else
      error -> reply.(conn, error)
    end
  end

  defp slug(conn, params) do
    case {Publication.subdomain_slug(conn.host), params["slug"]} do
      {{:ok, host_slug}, requested} when requested in [nil, host_slug] -> {:ok, host_slug}
      {{:ok, _}, _} -> {:error, :not_found}
      {_, slug} when is_binary(slug) and byte_size(slug) <= 63 -> {:ok, slug}
      _ -> {:error, :not_found}
    end
  end

  def effective_origin(conn, slug) do
    header = get_req_header(conn, "origin")
    canonical = Publication.origin_of(Publication.base_url())
    domain = Application.get_env(:ritmica, :public_domain, "ritmica.local")
    tenant = "https://" <> slug <> "." <> domain
    request_origin = conn |> Plug.Conn.request_url() |> origin_without_path()

    case header do
      [] ->
        nil

      [origin] when origin in [canonical, tenant] ->
        nil

      [^request_origin] ->
        nil

      [origin] ->
        if origin == Publication.origin_of("https://" <> conn.host) and
             Publication.subdomain_slug(conn.host) == {:ok, slug},
           do: nil,
           else: origin

      _ ->
        "invalid"
    end
  end

  def origin_without_path(url) do
    uri = URI.parse(url)
    URI.to_string(%{uri | path: nil, query: nil, fragment: nil})
  end

  defp cors(conn, nil), do: conn
  defp cors(conn, origin), do: put_resp_header(conn, "access-control-allow-origin", origin)

  def private_headers(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("x-content-type-options", "nosniff")
  end

  def token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      [] -> nil
      _ -> "invalid"
    end
  end

  def key(conn), do: List.first(get_req_header(conn, "idempotency-key"))

  def accepted(conn, {:ok, result}), do: conn |> put_status(202) |> json(%{data: result})
  def accepted(conn, error), do: response(conn, error)

  def response(conn, {:ok, result}), do: json(conn, %{data: result})

  def response(conn, {:error, {:unavailable, selections}}),
    do: conn |> put_status(409) |> json(%{error: :unavailable, selections: selections})

  def response(conn, {:error, {:rate_limited, seconds}}) do
    conn
    |> put_status(429)
    |> put_resp_header("retry-after", to_string(seconds))
    |> put_resp_header("access-control-expose-headers", "retry-after")
    |> json(%{error: :rate_limited})
  end

  def response(conn, {:error, %Ecto.Changeset{}}), do: response(conn, {:error, :invalid_input})

  def response(conn, {:error, reason}) when is_atom(reason) do
    status =
      case reason do
        :not_found ->
          404

        :block_disabled ->
          404

        :origin_forbidden ->
          403

        :provider_disabled ->
          403

        :contact_required ->
          401

        :expired ->
          410

        :pending ->
          202

        value
        when value in [:attempt_closed, :already_verified, :idempotency_conflict, :unavailable] ->
          409

        value when value in [:rate_limited, :attempt_limit] ->
          429

        value when value in [:provider_unavailable, :provider_not_configured] ->
          503

        _ ->
          422
      end

    conn |> put_status(status) |> json(%{error: reason})
  end

  def response(conn, _), do: conn |> put_status(422) |> json(%{error: :invalid_input})
end
