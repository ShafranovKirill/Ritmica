defmodule RitmicaWeb.StudioLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [id: 1]

  alias Ritmica.{Access, Organizations, Workplace}
  alias RitmicaWeb.{AdminFields, WorkplaceLayout}
  alias __MODULE__.{BranchSection, CatalogSection, RulesSection, ScheduleSection, TeamSection}

  @sections [
    {"branches", "Организация и филиалы"},
    {"team", "Команда"},
    {"services", "Услуги"},
    {"schedule", "Расписание"},
    {"rules", "Правила записи"}
  ]
  def sections(%{role: :owner}), do: @sections
  def sections(%{role: :admin}), do: [{"schedule", "Расписание"}]
  def sections(_), do: []

  def path(org, section, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    "/admin/organizations/#{org}/settings/#{section}" <>
      if(map_size(query) > 0, do: "?" <> URI.encode_query(query), else: "")
  end

  @impl true
  def mount(_, session, socket) do
    peer = if connected?(socket), do: get_connect_info(socket, :peer_data)

    {:ok,
     assign(socket,
       browser: session["workplace_browser"],
       ip: peer && peer.address,
       zones: AdminFields.zones(),
       status: nil,
       scope: 0,
       schedule_version: 0,
       data: nil
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    {:noreply,
     socket
     |> assign(
       params: params,
       status: nil,
       scope: socket.assigns.scope + 1
     )
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply, socket |> update(:schedule_version, &(&1 + 1)) |> refresh()}
  end

  def handle_info({:studio_saved, scope}, %{assigns: %{data: data}} = socket)
      when not is_nil(data) do
    if editor_context(socket.assigns).scope == scope do
      {:noreply,
       socket
       |> assign(status: "Сохранено.")
       |> update(:schedule_version, &(&1 + 1))
       |> refresh()}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:studio_saved, _scope}, socket), do: {:noreply, socket}

  @impl true
  def handle_event(event, params, socket) do
    cond do
      not authenticated?(socket) -> {:noreply, redirect(socket, to: "/admin/sign-in")}
      is_nil(socket.assigns.data) and event != "retry" -> {:noreply, refresh(socket)}
      true -> command(event, params, socket)
    end
  end

  defp editor_context(%{data: data, scope: scope, actor: actor, work_token: token}) do
    %{
      scope: to_string(scope),
      actor: actor,
      token: token,
      org: data.org.id,
      section: data.section
    }
  end

  defp authenticated?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "staff"))
  end

  defp refresh(socket) do
    if authenticated?(socket) do
      case load(socket.assigns.actor, socket.assigns.params) do
        {:ok, data} ->
          assign(socket, data: data)

        {:error, reason} ->
          assign(socket, data: nil, status: error_message(reason))
      end
    else
      socket |> assign(data: nil) |> redirect(to: "/admin/sign-in")
    end
  end

  defp load(actor, %{"org" => raw, "section" => section} = params) do
    org_id = id(raw)

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{id: ^org_id} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <- List.keymember?(sections(org), section, 0),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         {:ok, branch} <- choose(branches, params["branch"]),
         {:ok, details} <- load_section(actor, org_id, section, branch, params) do
      {:ok, Map.merge(details, %{org: org, section: section, branches: branches, branch: branch})}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp choose(items, nil), do: {:ok, List.first(items)}
  defp choose(items, raw), do: Access.found(Enum.find(items, &(&1.id == id(raw))))

  defp load_section(actor, org, "team", _, _), do: TeamSection.load(actor, org)

  defp load_section(actor, org, "rules", _, _), do: RulesSection.load(actor, org)

  defp load_section(actor, org, "schedule", branch, params),
    do: ScheduleSection.load(actor, org, branch, params)

  defp load_section(actor, org, "services", branch, params),
    do: CatalogSection.load(actor, org, branch, params)

  defp load_section(_, _, _, _, _), do: {:ok, %{}}

  defp command("retry", _, socket), do: {:noreply, socket |> assign(status: nil) |> refresh()}

  defp command("filters", params, %{assigns: %{data: data}} = socket) do
    branch = id(params["branch"]) || (data.branch && data.branch.id)

    query =
      case data.section do
        "schedule" ->
          day = search(params["day"])
          performer = id(params["performer"])

          %{
            "day" => day,
            "performer" => if(data.branch && branch == data.branch.id, do: performer)
          }
          |> Map.reject(fn {_, value} -> value in [nil, ""] end)

        "services" ->
          %{"q" => search(params["q"]), "category" => id(params["category"]) || ""}

        _ ->
          %{}
      end

    {:noreply,
     push_patch(socket, to: path(data.org.id, data.section, branch, query), replace: true)}
  end

  defp command(_, _, socket), do: {:noreply, refresh(socket)}

  defp search(text) when is_binary(text), do: String.slice(text, 0, 160)
  defp search(_), do: ""

  def error_message(:forbidden), do: "Нет доступа к разделу или операции."
  def error_message(:not_found), do: "Выбранный объект недоступен."
  def error_message(:invalid_code), do: "Проверьте код или запросите новый."
  def error_message(:rate_limited), do: "Повторите запрос позже."

  def error_message(:strong_confirmation_required),
    do: "Для снятия смены нужен код из рабочей почты."

  def error_message(:invalid_branch_grants), do: "Выберите филиалы для этой роли."

  def error_message(:performer_already_invited),
    do: "Для этой карточки уже есть действующее приглашение."

  def error_message(:performer_already_linked),
    do: "У этого исполнителя уже связан другой аккаунт."

  def error_message(:already_member), do: "У получателя уже есть доступ."
  def error_message(:invalid_email), do: "Проверьте рабочий email."

  def error_message(:cross_branch_reservation),
    do: "В расчёт входит бронь из филиала вне ваших полномочий."

  def error_message(_), do: "Проверьте данные операции."

  defp create_action(%{section: "branches"}), do: [{"Добавить филиал", "detail-branch-new"}]
  defp create_action(%{section: "team"}), do: [{"Добавить исполнителя", "detail-performer-new"}]

  defp create_action(%{section: "services", categories: []}),
    do: [{"Добавить категорию", "detail-category-new"}]

  defp create_action(%{section: "services"}), do: [{"Добавить услугу", "detail-service-new"}]
  defp create_action(_), do: []

  defp title(section), do: List.keyfind(@sections, section, 0) |> elem(1)
  defp role_label(role), do: WorkplaceLayout.role_label(role)
end
