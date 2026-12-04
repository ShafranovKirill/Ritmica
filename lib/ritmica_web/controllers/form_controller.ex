defmodule RitmicaWeb.FormController do
  use Phoenix.Controller, formats: [:json, :html]

  alias Ritmica.{
    CalendarFeed,
    ClientLogin,
    EmailContacts,
    EmailIdentity,
    Publication,
    PublicBooking
  }

  @selection ~w(branch_id service_id performer_id session_id starts_at)
  @preselection_headers "authorization, content-type, idempotency-key"

  def show(conn, params) do
    html? = Enum.any?(get_req_header(conn, "accept"), &String.contains?(&1, "text/html"))
    reply = if html?, do: &page_response(&1, &2, html_mode(params["embed"])), else: &response/2

    serve(
      conn,
      params,
      fn conn, {slug, _} = form ->
        conn = vary_accept(conn)
        mode = if html?, do: html_mode(params["embed"]), else: Map.get(params, "mode", "page")

        # CSP enforces the full ancestor chain. Embedded page rendering uses the
        # browser's referrer when available so a denied origin also gets an explanation.
        origin =
          if html?,
            do: frame_origin(conn),
            else: effective_origin(conn, slug) || params["embed_origin"]

        policy_mode = if html?, do: if(origin, do: "inline", else: "page"), else: mode

        result =
          PublicBooking.form(
            form,
            policy_mode,
            origin,
            Map.take(params, @selection),
            params["invite"]
          )

        reply.(conn, result)
      end,
      reply
    )
  end

  def availability(conn, params),
    do: serve(conn, params, &response(&1, PublicBooking.availability(&2, params)))

  def begin_login(conn, params),
    do: serve(conn, params, &response(&1, ClientLogin.begin(&2, params)))

  def login_status(conn, params),
    do: serve(conn, params, &response(&1, ClientLogin.status(&2, token(&1))))

  def start_login(conn, params) do
    serve(conn, params, fn conn, slug ->
      with {:ok, provider} <- provider(params["provider"]) do
        response(conn, ClientLogin.start(slug, token(conn), provider, params))
      else
        error -> response(conn, error)
      end
    end)
  end

  def request_email_login(conn, params) do
    serve(conn, params, fn conn, form ->
      accepted(conn, EmailIdentity.request(form, token(conn), params, conn.remote_ip))
    end)
  end

  def confirm_email_login(conn, params) do
    serve(conn, params, &response(&1, EmailIdentity.confirm(&2, token(&1), params)))
  end

  def email_profile(conn, params) do
    serve(conn, params, &response(&1, EmailIdentity.profile(&2, token(&1))))
  end

  def email_recovery_profile(conn, params) do
    serve(conn, params, &response(&1, EmailIdentity.recovery_profile(&2, token(&1))))
  end

  def complete_email_recovery(conn, params) do
    serve(conn, params, &response(&1, EmailIdentity.complete_recovery(&2, token(&1))))
  end

  def revoke_email(conn, params) do
    serve(conn, params, &response(&1, EmailIdentity.revoke(&2, token(&1))))
  end

  def remove_client_method(conn, params) do
    serve(conn, params, &response(&1, EmailIdentity.remove_method(&2, token(&1), params["id"])))
  end

  def contact_email(conn, params) do
    serve(conn, params, &response(&1, EmailContacts.status(&2, token(&1))))
  end

  def request_contact_email(conn, params) do
    serve(conn, params, fn conn, form ->
      accepted(conn, EmailContacts.request(form, token(conn), params, conn.remote_ip))
    end)
  end

  def confirm_contact_email(conn, params) do
    serve(conn, params, &response(&1, EmailContacts.confirm(&2, token(&1), params)))
  end

  def use_account_email(conn, params) do
    serve(conn, params, &response(&1, EmailContacts.use_account(&2, token(&1), params)))
  end

  def disable_contact_email(conn, params) do
    serve(conn, params, &response(&1, EmailContacts.disable(&2, token(&1))))
  end

  def launch_login(conn, %{"ticket" => ticket}) do
    conn = private_headers(conn)

    with :ok <- callback_origin(conn, :vk),
         {:ok, launch} <- ClientLogin.launch(ticket) do
      conn
      |> put_resp_cookie(attempt_cookie(launch.state), launch.token,
        secure: true,
        http_only: true,
        same_site: "Lax",
        path: "/client-login/",
        max_age: 300
      )
      |> redirect(external: launch.url)
    else
      error -> response(conn, error)
    end
  end

  def verify_login(conn, params) do
    serve(conn, params, fn conn, slug ->
      with {:ok, provider} <- provider(params["provider"]) do
        response(conn, ClientLogin.verify(slug, token(conn), provider, params["state"], params))
      else
        error -> response(conn, error)
      end
    end)
  end

  def callback(conn, %{"provider" => "vk", "payload" => payload})
      when is_binary(payload) and byte_size(payload) <= 8192 do
    case Jason.decode(payload) do
      {:ok, %{} = decoded} ->
        callback(conn, Map.put(Map.take(decoded, ~w(state code device_id)), "provider", "vk"))

      _ ->
        response(private_headers(conn), {:error, :invalid_proof})
    end
  end

  def callback(conn, %{"provider" => raw, "state" => state} = params)
      when is_binary(state) and byte_size(state) == 43 do
    conn = conn |> private_headers() |> fetch_cookies()
    cookie = attempt_cookie(state)

    with {:ok, provider} when provider in [:vk, :telegram] <- provider(raw),
         :ok <- callback_origin(conn, provider),
         {:ok, flow} <- ClientLogin.oauth_callback(provider, conn.req_cookies[cookie], params) do
      conn = delete_resp_cookie(conn, cookie, path: "/client-login/", secure: true)
      destination = flow.return_to

      if String.starts_with?(destination, "/"),
        do: redirect(conn, to: destination),
        else: redirect(conn, external: destination)
    else
      {:ok, _} -> response(conn, {:error, :not_found})
      error -> response(conn, error)
    end
  end

  def callback(conn, _), do: response(private_headers(conn), {:error, :not_found})

  def book(conn, params),
    do: serve(conn, params, &response(&1, PublicBooking.book(&2, token(&1), key(&1), params)))

  def history(conn, params),
    do: serve(conn, params, &response(&1, PublicBooking.history(&2, token(&1))))

  def cancel(conn, params) do
    serve(conn, params, fn conn, slug ->
      response(
        conn,
        PublicBooking.cancel(slug, token(conn), key(conn), params["id"], params["reason"])
      )
    end)
  end

  def reschedule(conn, params) do
    serve(conn, params, fn conn, slug ->
      response(
        conn,
        PublicBooking.reschedule(slug, token(conn), key(conn), params["id"], params["selection"])
      )
    end)
  end

  def repeat(conn, params),
    do: serve(conn, params, &response(&1, PublicBooking.repeat(&2, token(&1), params["id"])))

  def preflight(conn, params) do
    serve(conn, params, fn conn, _ ->
      conn
      |> put_resp_header("access-control-allow-methods", "GET, POST, OPTIONS")
      |> put_resp_header("access-control-allow-headers", @preselection_headers)
      |> send_resp(204, "")
    end)
  end

  def calendar(conn, %{"feed" => feed}) do
    conn = private_headers(conn)

    with [token, ""] <- String.split(feed, ".ics", parts: 2),
         {:ok, calendar} <- CalendarFeed.render(token) do
      conn
      |> put_resp_content_type("text/calendar")
      |> send_resp(200, calendar)
    else
      _ -> response(conn, {:error, :not_found})
    end
  end

  defp serve(conn, params, fun, reply \\ &response/2) do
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

  defp effective_origin(conn, slug) do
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

  defp origin_without_path(url) do
    uri = URI.parse(url)
    URI.to_string(%{uri | path: nil, query: nil, fragment: nil})
  end

  defp frame_origin(conn) do
    case {get_req_header(conn, "sec-fetch-dest"), get_req_header(conn, "referer")} do
      {["iframe"], [referrer]} ->
        origin = origin_without_path(referrer)
        own = conn |> Plug.Conn.request_url() |> origin_without_path()
        if origin != own, do: origin

      _ ->
        nil
    end
  end

  defp html_mode(mode) when mode in ~w(inline modal groups), do: mode
  defp html_mode(_), do: "page"

  defp page_response(conn, {:ok, form}, mode) do
    api = conn.request_path
    body = RitmicaWeb.PublicPage.document(%{form: form, api: api, mode: mode})
    conn |> vary_accept() |> html(Phoenix.HTML.Safe.to_iodata(body))
  end

  defp page_response(conn, {:error, reason}, _) do
    {status, message} =
      case reason do
        :origin_forbidden -> {403, "Этот сайт не разрешён для встраивания формы."}
        :invalid_preselection -> {422, "Услуга, специалист или филиал по этой ссылке недоступны."}
        _ -> {404, "Онлайн-запись сейчас недоступна."}
      end

    conn
    |> vary_accept()
    |> put_status(status)
    |> html(
      "<!doctype html><html lang=ru><meta charset=utf-8><title>Онлайн-запись</title><p>#{message}</p></html>"
    )
  end

  defp vary_accept(conn), do: put_resp_header(conn, "vary", "Accept, Origin")

  defp callback_origin(conn, provider) when provider in [:vk, :telegram] do
    if conn.host == URI.parse(Publication.base_url()).host,
      do: :ok,
      else: {:error, :canonical_login_required}
  end

  defp callback_origin(_, _), do: :ok

  defp cors(conn, nil), do: conn
  defp cors(conn, origin), do: put_resp_header(conn, "access-control-allow-origin", origin)

  defp private_headers(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("x-content-type-options", "nosniff")
  end

  defp token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      [] -> nil
      _ -> "invalid"
    end
  end

  defp key(conn), do: List.first(get_req_header(conn, "idempotency-key"))

  defp attempt_cookie(state),
    do: "ritmica_login_" <> Base.url_encode64(:crypto.hash(:sha256, state), padding: false)

  defp provider("vk"), do: {:ok, :vk}
  defp provider("telegram"), do: {:ok, :telegram}
  defp provider("call"), do: {:ok, :call}
  defp provider("sms"), do: {:ok, :sms}
  defp provider(_), do: {:error, :not_found}

  defp accepted(conn, {:ok, result}), do: conn |> put_status(202) |> json(%{data: result})
  defp accepted(conn, error), do: response(conn, error)

  defp response(conn, {:ok, result}), do: json(conn, %{data: result})

  defp response(conn, {:error, {:unavailable, selections}}),
    do: conn |> put_status(409) |> json(%{error: :unavailable, selections: selections})

  defp response(conn, {:error, {:rate_limited, seconds}}) do
    conn
    |> put_status(429)
    |> put_resp_header("retry-after", to_string(seconds))
    |> put_resp_header("access-control-expose-headers", "retry-after")
    |> json(%{error: :rate_limited})
  end

  defp response(conn, {:error, %Ecto.Changeset{}}), do: response(conn, {:error, :invalid_input})

  defp response(conn, {:error, reason}) when is_atom(reason) do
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

  defp response(conn, _), do: conn |> put_status(422) |> json(%{error: :invalid_input})
end
