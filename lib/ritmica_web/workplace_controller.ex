defmodule RitmicaWeb.WorkplaceController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]

  alias Ritmica.{DataExchange, Identity, Organizations, Workplace}
  alias RitmicaWeb.{WorkplaceAuth, WorkplaceLayout}

  def sign_in(conn, _), do: page(conn)

  def issue(conn, %{"email" => email}) do
    purpose = purpose(conn)
    browser = get_session(conn, :workplace_browser) || Workplace.random_token()
    conn = put_session(conn, :workplace_browser, browser)

    case Workplace.issue(email, purpose, browser, conn.remote_ip) do
      {:ok, challenge} ->
        conn
        |> put_session("challenge_#{purpose}", challenge)
        |> page("Если адрес подключён к кабинету, код отправлен.")

      {:error, :rate_limited} ->
        conn |> put_status(:too_many_requests) |> page("Повторите запрос позже.")

      {:error, :invalid_email} ->
        conn |> put_status(:unprocessable_entity) |> page("Проверьте рабочий email.")

      {:error, _} ->
        conn |> put_status(:service_unavailable) |> page("Отправка кода временно недоступна.")
    end
  end

  def issue(conn, _), do: conn |> put_status(:unprocessable_entity) |> page()

  def verify(conn, %{"code" => code}) do
    purpose = purpose(conn)
    browser = get_session(conn, :workplace_browser)
    challenge = get_session(conn, "challenge_#{purpose}")

    case Workplace.verify(purpose, browser, challenge, code) do
      {:ok, token} ->
        Workplace.revoke(get_session(conn, "workplace_#{purpose}"))

        conn
        |> configure_session(renew: true)
        |> delete_session("challenge_#{purpose}")
        |> put_session("workplace_#{purpose}", token)
        |> redirect(to: WorkplaceAuth.prefix(purpose))

      {:error, _} ->
        conn |> put_status(:unprocessable_entity) |> page("Проверьте код или запросите новый.")
    end
  end

  def verify(conn, _), do: conn |> put_status(:unprocessable_entity) |> page()

  def sign_out(conn, _) do
    purpose = purpose(conn)
    Workplace.revoke(get_session(conn, "workplace_#{purpose}"))

    conn
    |> delete_session("workplace_#{purpose}")
    |> delete_session("challenge_#{purpose}")
    |> redirect(to: WorkplaceAuth.prefix(purpose) <> "/sign-in")
  end

  def invitation_link(conn, %{"token" => token})
      when is_binary(token) and byte_size(token) == 43 do
    conn
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_session("workplace_invite", token)
    |> redirect(to: "/admin")
  end

  def invitation_link(conn, _), do: redirect(conn, to: "/admin")

  def accept_invitation(conn, params) do
    token =
      if params["invite"] == "", do: get_session(conn, "workplace_invite"), else: params["invite"]

    case Workplace.authenticate(get_session(conn, "workplace_staff"), "staff") do
      {:ok, session} ->
        case Identity.accept_invitation(session.account_id, token) do
          {:ok, member} ->
            conn
            |> delete_session("workplace_invite")
            |> redirect(to: invitation_destination(member))

          {:error, _} ->
            invite = Identity.invitation_details(session.account_id, token)
            render_page(conn, :invitation_result, %{invitation: invite}, :unprocessable_entity)
        end

      {:error, :unauthenticated} ->
        redirect(conn, to: "/admin/sign-in")
    end
  end

  defp invitation_destination(%{account_id: actor, organization_id: org, role: :performer}) do
    case Organizations.list_branches(actor, org) do
      {:ok, [%{id: branch}]} -> "/admin/organizations/#{org}/branches/#{branch}/journal"
      _ -> "/admin/organizations/#{org}"
    end
  end

  defp invitation_destination(member), do: "/admin/organizations/#{member.organization_id}"

  def dismiss_invitation(conn, _) do
    conn |> delete_session("workplace_invite") |> redirect(to: "/admin")
  end

  def download(conn, %{"org" => raw_org, "id" => raw_id}) do
    with {:ok, session} <- Workplace.authenticate(get_session(conn, "workplace_staff"), "staff"),
         {:ok, org} <- download_id(raw_org),
         {:ok, id} <- download_id(raw_id),
         {:ok, file} <- DataExchange.download(session.account_id, org, id) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> send_download({:binary, file.bytes}, filename: file.name, content_type: file.mime_type)
    else
      {:error, :unauthenticated} -> redirect(conn, to: "/admin/sign-in")
      _ -> conn |> put_status(:not_found) |> text("Объект недоступен.")
    end
  end

  defp download_id(raw) when is_binary(raw) and byte_size(raw) <= 19 do
    case Integer.parse(raw) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end

  defp download_id(_), do: {:error, :not_found}

  defp purpose(%{path_info: ["operator" | _]}), do: "operator"
  defp purpose(_), do: "staff"

  defp page(conn, message \\ nil) do
    purpose = purpose(conn)
    token = if purpose == "staff", do: get_session(conn, "workplace_invite")
    invitation = if is_binary(token), do: Identity.invitation_details(nil, token)

    render_page(
      conn,
      :sign_in,
      %{
        prefix: WorkplaceAuth.prefix(purpose),
        challenge: get_session(conn, "challenge_#{purpose}"),
        message: message,
        invitation: invitation,
        error?: conn.status != nil && conn.status >= 400
      },
      conn.status || :ok
    )
  end

  defp render_page(conn, template, assigns, status) do
    body = apply(WorkplaceLayout, template, [assigns])

    conn
    |> put_status(status)
    |> put_resp_header("cache-control", "no-store")
    |> html(Phoenix.HTML.Safe.to_iodata(body))
  end
end
