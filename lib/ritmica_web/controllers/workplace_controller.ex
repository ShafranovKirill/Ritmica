defmodule RitmicaWeb.WorkplaceController do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Controller, formats: [:html]

  alias Ritmica.{DataExchange, Identity, NetworkRecords, Workplace}
  alias RitmicaWeb.{NetworkWorkspace, WorkplaceAuth, WorkplaceLayout, WorkplaceScope}

  def language(conn, %{"locale" => locale} = params) when locale in ["ru", "en"] do
    prefix = WorkplaceAuth.prefix(purpose(conn))
    target = params["return_to"] || prefix

    path =
      if is_binary(target) and
           String.starts_with?(target, [prefix <> "/", prefix <> "?", prefix <> "#"]) and
           not String.contains?(target, ["\\", "\r", "\n"]),
         do: target,
         else: prefix

    conn |> put_session("workplace_locale", locale) |> redirect(to: path)
  end

  def language(conn, _), do: send_resp(conn, 400, "")

  def sign_in(conn, _), do: page(conn)

  def recover(conn, _) do
    conn
    |> delete_session("challenge_#{purpose(conn)}")
    |> delete_session("recovery_proof_#{purpose(conn)}")
    |> page()
  end

  def login(conn, %{"email" => email, "password" => password}) do
    case Workplace.password_login(email, password, purpose(conn)) do
      {:ok, token} ->
        signed_in(conn, token)

      {:error, :invalid_email} ->
        conn
        |> put_status(:unprocessable_entity)
        |> page(gettext("Введите адрес в формате name@example.com."))

      _ ->
        conn
        |> put_status(:unauthorized)
        |> page(gettext("Не удалось войти. Проверьте адрес почты и пароль."))
    end
  end

  def login(conn, _), do: conn |> put_status(:unprocessable_entity) |> page()

  def issue(conn, %{"email" => email}) do
    purpose = purpose(conn)
    browser = get_session(conn, :workplace_browser) || Workplace.random_token()
    conn = put_session(conn, :workplace_browser, browser)

    case Workplace.issue(email, purpose, browser, conn.remote_ip) do
      {:ok, challenge} ->
        conn
        |> delete_session("recovery_proof_#{purpose}")
        |> put_session("challenge_#{purpose}", challenge)
        |> page(gettext("Если адрес подключён к кабинету, код отправлен."))

      {:error, :rate_limited} ->
        conn |> put_status(:too_many_requests) |> page(gettext("Повторите запрос позже."))

      {:error, :invalid_email} ->
        conn
        |> put_status(:unprocessable_entity)
        |> page(gettext("Введите почту или телефон с кодом страны."))

      {:error, _} ->
        conn
        |> put_status(:service_unavailable)
        |> page(gettext("Отправка кода временно недоступна."))
    end
  end

  def issue(conn, _), do: conn |> put_status(:unprocessable_entity) |> page()

  def confirm_code(conn, %{"code" => code}) do
    role = purpose(conn)

    case Workplace.confirm_recovery_code(
           role,
           get_session(conn, :workplace_browser),
           get_session(conn, "challenge_#{role}"),
           code
         ) do
      {:ok, proof} ->
        conn |> put_session("recovery_proof_#{role}", proof) |> page()

      _ ->
        conn
        |> put_status(:unprocessable_entity)
        |> page(gettext("Проверьте код или запросите новый."))
    end
  end

  def confirm_code(conn, _), do: conn |> put_status(:unprocessable_entity) |> page()

  def verify(conn, %{"password" => password}) do
    purpose = purpose(conn)
    browser = get_session(conn, :workplace_browser)
    challenge = get_session(conn, "challenge_#{purpose}")

    case Workplace.finish_recovery(
           purpose,
           browser,
           challenge,
           get_session(conn, "recovery_proof_#{purpose}"),
           password
         ) do
      {:ok, token} ->
        signed_in(conn, token)

      {:error, :weak_password} ->
        conn |> put_status(:unprocessable_entity) |> page(gettext("Введите минимум 12 символов."))

      {:error, _} ->
        conn
        |> delete_session("recovery_proof_#{purpose}")
        |> delete_session("challenge_#{purpose}")
        |> put_status(:unprocessable_entity)
        |> page(gettext("Запросите новый код подтверждения."))
    end
  end

  def verify(conn, _), do: conn |> put_status(:unprocessable_entity) |> page()

  def initial_password(conn, _) do
    if Workplace.initial_password?(get_session(conn, "workplace_staff")),
      do: render_page(conn, :initial_password, %{message: nil}, :ok),
      else: redirect(conn, to: "/panel")
  end

  def finish_initial_password(conn, params) do
    choice = if params["choice"] == "skip", do: :skip, else: params["password"]

    case Workplace.finish_initial_password(get_session(conn, "workplace_staff"), choice) do
      {:ok, _} ->
        redirect(conn, to: "/panel")

      {:error, :weak_password} ->
        render_page(
          conn,
          :initial_password,
          %{message: gettext("Введите пароль длиной от 12 символов.")},
          :unprocessable_entity
        )

      _ ->
        redirect(conn, to: "/panel")
    end
  end

  defp signed_in(conn, token) do
    purpose = purpose(conn)
    conn = end_visit(conn)
    browser = get_session(conn, :workplace_browser) || Workplace.random_token()
    Workplace.revoke(get_session(conn, "workplace_#{purpose}"))

    path =
      if purpose == "staff" and Workplace.initial_password?(token),
        do: "/panel/initial-password",
        else: WorkplaceAuth.prefix(purpose)

    conn
    |> configure_session(renew: true)
    |> delete_session("challenge_#{purpose}")
    |> delete_session("recovery_proof_#{purpose}")
    |> put_session(:workplace_browser, browser)
    |> put_session("workplace_#{purpose}", token)
    |> redirect(to: path)
  end

  def enter_organization(conn, %{"org" => raw} = params) do
    with {:ok, org} <- WorkplaceScope.id_param(raw),
         {:ok, visit} <-
           Workplace.enter_organization(get_session(conn, "workplace_operator"), org) do
      conn = end_visit(conn)

      conn
      |> put_session("previous_staff", get_session(conn, "workplace_staff"))
      |> put_session("workplace_visit", true)
      |> put_session("workplace_staff", visit)
      |> redirect(to: operator_destination(org, visit, params))
    else
      {:error, :unauthenticated} -> redirect(conn, to: "/admin/sign-in")
      _ -> send_resp(conn, 404, "")
    end
  end

  defp operator_destination(org, visit, params) do
    with {:ok, %{account_id: actor}} <- Workplace.authenticate(visit, "staff"),
         {:ok, branches} <- Ritmica.Organizations.list_branches(actor, org) do
      branch = NetworkWorkspace.source(branches, params["branch"])
      operator_section(org, actor, branch, params["section"])
    else
      _ -> "/panel/companies/#{org}/network"
    end
  end

  defp operator_section(org, _, branch, section) when section in ["team", "services"],
    do: NetworkWorkspace.path(org, section, branch && branch.id)

  defp operator_section(org, _, nil, _), do: "/panel/companies/#{org}/network"

  defp operator_section(org, _, branch, "schedule"),
    do: "/panel/companies/#{org}/locations/#{branch.id}/work-schedule"

  defp operator_section(org, _, branch, "branch"),
    do: RitmicaWeb.StudioNavigation.path(org, "branches", branch.id)

  defp operator_section(org, actor, branch, "master_profile") do
    case Ritmica.Catalog.list_performers(actor, org) do
      {:ok, [person]} -> NetworkWorkspace.path(org, "team/#{person.id}", branch.id)
      _ -> NetworkWorkspace.path(org, :team, branch.id)
    end
  end

  defp operator_section(org, _, branch, _),
    do: RitmicaWeb.JournalPaths.journal_path(org, branch.id, %{})

  def leave_organization(conn, _), do: conn |> end_visit() |> redirect(to: "/admin")

  defp end_visit(conn) do
    if get_session(conn, "workplace_visit") do
      Workplace.revoke(get_session(conn, "workplace_staff"))

      conn
      |> put_session("workplace_staff", get_session(conn, "previous_staff"))
      |> delete_session("previous_staff")
      |> delete_session("workplace_visit")
    else
      conn
    end
  end

  def sign_out(conn, params) do
    if purpose(conn) == "staff" and get_session(conn, "workplace_visit") do
      leave_organization(conn, params)
    else
      sign_out_account(conn)
    end
  end

  defp sign_out_account(conn) do
    purpose = purpose(conn)
    conn = end_visit(conn)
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
    |> redirect(to: "/panel")
  end

  def invitation_link(conn, _), do: redirect(conn, to: "/panel")

  def accept_invitation(conn, _) do
    token = get_session(conn, "workplace_invite")

    case Workplace.authenticate(get_session(conn, "workplace_staff"), "staff") do
      {:ok, session} ->
        case Identity.accept_invitation(session.account_id, token) do
          {:ok, member} ->
            open_invited_organization(conn, session.account_id, member.organization_id)

          {:error, :email_verification_required} = error ->
            render_page(conn, :invitation_result, %{invitation: error}, :unprocessable_entity)

          {:error, _} ->
            case Identity.invitation_details(session.account_id, token) do
              {:ok, %{state: :accepted, id: org}} ->
                open_invited_organization(conn, session.account_id, org)

              invite ->
                render_page(
                  conn,
                  :invitation_result,
                  %{invitation: invite},
                  :unprocessable_entity
                )
            end
        end

      {:error, :unauthenticated} ->
        redirect(conn, to: "/panel/sign-in")
    end
  end

  defp open_invited_organization(conn, actor, org) do
    conn
    |> delete_session("workplace_invite")
    |> redirect(to: WorkplaceScope.organization_entry_path(actor, org))
  end

  def dismiss_invitation(conn, _) do
    conn |> delete_session("workplace_invite") |> redirect(to: "/panel")
  end

  def staff_avatar(conn, %{"org" => raw_org, "branch" => raw_branch, "id" => raw_id}) do
    conn = put_resp_header(conn, "cache-control", "private, no-cache")

    with {:ok, session} <- Workplace.authenticate(get_session(conn, "workplace_staff"), "staff"),
         {:ok, org} <- download_id(raw_org),
         {:ok, branch} <- download_id(raw_branch),
         {:ok, id} <- download_id(raw_id),
         {:ok, photo} <- Ritmica.Catalog.performer_thumbnail(session.account_id, org, branch, id) do
      case photo do
        "/panel/companies/" <> _ = path ->
          redirect(conn, to: path)

        "data:image/webp;base64," <> encoded ->
          tag = ~s("#{Base.url_encode64(:crypto.hash(:sha256, encoded), padding: false)}")
          conn = put_resp_header(conn, "etag", tag)

          if tag in get_req_header(conn, "if-none-match") do
            send_resp(conn, 304, "")
          else
            conn |> put_resp_content_type("image/webp") |> send_resp(200, Base.decode64!(encoded))
          end

        nil ->
          send_resp(conn, 204, "")
      end
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  def report_download(conn, %{"org" => raw, "id" => id}) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, session} <- Workplace.authenticate(get_session(conn, "workplace_staff"), "staff"),
         {:ok, org} <- download_id(raw),
         {:ok, file} <- Ritmica.Reports.download_export(session.account_id, org, id) do
      send_download(conn, {:binary, file.bytes},
        filename: file.name,
        content_type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
      )
    else
      {:error, :unauthenticated} ->
        redirect(conn, to: "/panel/sign-in")

      {:error, :pending} ->
        conn
        |> put_status(:accepted)
        |> text(gettext("Файл ещё готовится. Обновите страницу через минуту."))

      _ ->
        conn |> put_status(:not_found) |> text(gettext("Файл недоступен."))
    end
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
      {:error, :unauthenticated} -> redirect(conn, to: "/panel/sign-in")
      _ -> conn |> put_status(:not_found) |> text(gettext("Объект недоступен."))
    end
  end

  def network_export(conn, %{"org" => raw_org, "kind" => raw_kind} = params)
      when raw_kind in ["records", "customers"] do
    kind = if raw_kind == "records", do: :records, else: :customers

    with {:ok, session} <- Workplace.authenticate(get_session(conn, "workplace_staff"), "staff"),
         {:ok, org} <- download_id(raw_org),
         {:ok, file} <- NetworkRecords.export(session.account_id, org, kind, params) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> send_download({:binary, file.bytes},
        filename: file.name,
        content_type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
      )
    else
      {:error, :unauthenticated} ->
        redirect(conn, to: "/panel/sign-in")

      {:error, :export_too_large} ->
        conn
        |> put_status(:unprocessable_entity)
        |> text(gettext("Для экспорта сузьте выборку до 1000 строк."))

      _ ->
        network_export(conn, %{})
    end
  end

  def network_export(conn, _),
    do: conn |> put_status(:not_found) |> text(gettext("Объект недоступен."))

  defp download_id(raw) when is_binary(raw) and byte_size(raw) <= 19 do
    case Integer.parse(raw) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end

  defp download_id(_), do: {:error, :not_found}

  def legacy_admin(%{path_info: ["operator" | rest]} = conn, _) do
    legacy_redirect(conn, ["admin" | rest])
  end

  def legacy_panel(%{path_info: ["admin" | rest]} = conn, _) do
    legacy_redirect(conn, ["panel" | rest])
  end

  defp legacy_redirect(conn, segments) do
    path =
      segments
      |> Enum.map(fn
        "organizations" -> "companies"
        "branches" -> "locations"
        segment -> URI.encode(segment, &URI.char_unreserved?/1)
      end)
      |> Enum.join("/")

    query = if conn.query_string == "", do: "", else: "?" <> conn.query_string
    redirect(conn, to: "/" <> path <> query)
  end

  defp purpose(%{path_info: ["admin" | _]}), do: "operator"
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
        recovery: List.last(conn.path_info) in ["password", "verify", "register", "confirm-code"],
        verified: get_session(conn, "recovery_proof_#{purpose}") != nil,
        registration: List.last(conn.path_info) == "register",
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
