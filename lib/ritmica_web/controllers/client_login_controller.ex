defmodule RitmicaWeb.ClientLoginController do
  @moduledoc false
  use Phoenix.Controller, formats: [:json, :html]
  alias Ritmica.{ClientLogin, EmailIdentity, Publication}

  import RitmicaWeb.PublicFormRequest,
    only: [serve: 3, response: 2, accepted: 2, token: 1, private_headers: 1]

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

  defp callback_origin(conn, provider) when provider in [:vk, :telegram] do
    if conn.host == URI.parse(Publication.base_url()).host,
      do: :ok,
      else: {:error, :canonical_login_required}
  end

  defp callback_origin(_, _), do: :ok

  defp attempt_cookie(state),
    do: "ritmica_login_" <> Base.url_encode64(:crypto.hash(:sha256, state), padding: false)

  defp provider("vk"), do: {:ok, :vk}
  defp provider("telegram"), do: {:ok, :telegram}
  defp provider("call"), do: {:ok, :call}
  defp provider("sms"), do: {:ok, :sms}
  defp provider(_), do: {:error, :not_found}
end
