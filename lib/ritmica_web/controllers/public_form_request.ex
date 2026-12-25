defmodule RitmicaWeb.PublicFormRequest do
  @moduledoc false
  import Phoenix.Controller, only: [json: 2]
  import Plug.Conn

  alias Ritmica.Publication
  alias Ritmica.SiteAddresses.Host

  def serve(conn, _params, fun, reply \\ &response/2) do
    conn = response_headers(conn)

    with {:ok, slug, selector} <- scope(conn) do
      origin = effective_origin(conn)
      form = {slug, selector, origin}

      case resolve(form, fun) do
        {:ok, {origins, result}} ->
          conn =
            conn
            |> frame_ancestors(origins)
            |> cors(origin)

          if is_function(fun, 2), do: fun.(conn, form), else: reply.(conn, result)

        error ->
          reply.(conn, error)
      end
    else
      error -> reply.(conn, error)
    end
  rescue
    DBConnection.ConnectionError ->
      reply.(response_headers(conn), {:error, :temporarily_unavailable})

    error in Postgrex.Error ->
      if error.postgres[:code] in [:query_canceled, :lock_not_available],
        do: reply.(response_headers(conn), {:error, :temporarily_unavailable}),
        else: reraise(error, __STACKTRACE__)
  end

  defp resolve(form, {:options, params}),
    do: Ritmica.PublicBooking.published_options(form, params)

  defp resolve(form, {:gallery_photo, params}),
    do: Publication.gallery_photo_source(form, params)

  defp resolve(form, fun) do
    Publication.with_form(form, fn org, _, content ->
      result = if is_function(fun, 3), do: fun.(form, org.id, content)
      {:ok, {content["origins"], result}}
    end)
  end

  # Only route parameters may select a form or organization.
  defp scope(conn) do
    requested = conn.path_params["slug"]
    form_slug = conn.path_params["form_slug"]
    branch_path = conn.path_params["branch_path"]

    selector =
      cond do
        is_binary(form_slug) -> {:slug, form_slug}
        is_binary(branch_path) -> :primary
        conn.path_info in [[], ["_ritmica_gallery_photo"]] -> :primary
        true -> :default_path
      end

    with {:ok, slug} <- organization_slug(conn.host, requested, selector == :default_path) do
      selector = booking_link_selector(selector, conn.path_params["booking_link"])

      with {:ok, selector} <- branch_selector(slug, branch_path, selector) do
        {:ok, slug, selector}
      end
    end
  end

  defp booking_link_selector(selector, key) when is_binary(key), do: {:link, selector, key}
  defp booking_link_selector(selector, _), do: selector

  defp branch_selector(_, nil, selector), do: {:ok, selector}

  defp branch_selector(slug, path, selector) do
    with {:ok, organization} <- Ritmica.Scheduling.public_organization(slug),
         {:ok, %{branch_id: branch_id, currently_published: true}} <-
           Ritmica.SiteAddresses.resolve_branch_path(organization.id, path) do
      {:ok, {:branch, selector, branch_id}}
    else
      {:ok, %{currently_published: false}} -> {:error, :branch_closed}
      _ -> {:error, :not_found}
    end
  end

  def organization_slug(host, requested, legacy? \\ true) do
    if Host.canonical_host?(host) do
      if is_binary(requested) and byte_size(requested) in 1..63 and
           Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/, requested),
         do: {:ok, requested},
         else: {:error, :not_found}
    else
      case Ritmica.SiteAddresses.resolve(String.downcase(host), legacy?) do
        {:ok, slug} when requested in [nil, slug] -> {:ok, slug}
        _ -> {:error, :not_found}
      end
    end
  end

  def effective_origin(conn) do
    case get_req_header(conn, "origin") do
      [] -> nil
      [origin] -> if own_origin?(conn, origin), do: nil, else: origin
      _ -> "invalid"
    end
  end

  def own_origin?(conn, origin) do
    request_origin = conn |> Plug.Conn.request_url() |> origin_without_path()
    # TLS may terminate at the ingress. Forwarded host headers never set the scope.
    origin == request_origin or origin == Publication.origin_of("https://" <> conn.host)
  end

  defp response_headers(conn) do
    conn
    |> private_headers()
    |> put_resp_header("vary", "Accept, Origin")
    |> put_resp_header("content-security-policy", "frame-ancestors 'none'")
  end

  def origin_without_path(url) do
    uri = URI.parse(url)
    URI.to_string(%{uri | path: nil, query: nil, fragment: nil})
  end

  defp cors(conn, nil), do: conn
  defp cors(conn, origin), do: put_resp_header(conn, "access-control-allow-origin", origin)

  def frame_ancestors(conn, origins) do
    ancestors = Enum.map_join(origins, "", &(" " <> &1))
    put_resp_header(conn, "content-security-policy", "frame-ancestors 'self'" <> ancestors)
  end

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

  def response(conn, {:error, {:invalid_fields, fields}}) do
    conn |> put_status(422) |> json(%{error: :invalid_input, fields: fields})
  end

  def response(conn, {:error, %Ecto.Changeset{}}), do: response(conn, {:error, :invalid_input})

  def response(conn, {:error, reason}) when is_atom(reason) do
    status =
      case reason do
        :not_found ->
          404

        :block_disabled ->
          404

        :branch_closed ->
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
        when value in [
               :attempt_closed,
               :already_verified,
               :idempotency_conflict,
               :unavailable,
               :offer_changed
             ] ->
          409

        value when value in [:rate_limited, :attempt_limit] ->
          429

        value
        when value in [:provider_unavailable, :provider_not_configured, :temporarily_unavailable] ->
          503

        _ ->
          422
      end

    conn |> put_status(status) |> json(%{error: reason})
  end

  def response(conn, _), do: conn |> put_status(422) |> json(%{error: :invalid_input})
end
