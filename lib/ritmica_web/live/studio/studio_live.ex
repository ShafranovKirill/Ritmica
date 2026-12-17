defmodule RitmicaWeb.StudioLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [id: 1]

  alias Ritmica.{Access, Organizations, Workplace}
  alias RitmicaWeb.NetworkWorkspace
  alias __MODULE__.{BranchSection, CatalogSection, RulesSection, ScheduleSection, TeamSection}

  @network_sections %{
    network_promotions: "loyalty/promotions",
    network_entry: "branches",
    network_branches: "branches",
    network_settings: :settings_index,
    network_profile: "profile",
    channel_site: "channels/site",
    channel_app: "channels/app",
    network_service_categories: "services/categories",
    network_services: "services",
    network_roles: "team/roles",
    network_team: "team",
    network_payments: "payments"
  }

  defp localized_sections(),
    do: [
      {"branches", gettext("Настройки филиала")},
      {"categories", gettext("Категории")},
      {"services", gettext("Услуги")},
      {"schedule", gettext("Смены и перерывы")}
    ]

  def sections(%{role: :owner}), do: localized_sections()

  def sections(%{role: :admin} = org) do
    for {key, label} <- localized_sections(),
        {section, permission} <- [
          {"branches", :edit_branch},
          {"schedule", :schedule},
          {"services", :edit_branch},
          {"categories", :edit_branch}
        ],
        key == section and Ritmica.Permissions.available?(org, permission),
        do: {key, label}
  end

  def sections(_), do: []

  def path(org, section, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    suffix = if section == :settings_index, do: "", else: "/#{section}"

    "/admin/organizations/#{org}/settings#{suffix}" <>
      if(map_size(query) > 0, do: "?" <> URI.encode_query(query), else: "")
  end

  def network_path(org, branch, params \\ %{}) do
    if params["add_branch"] == "1" do
      NetworkWorkspace.path(org, :branches, branch, params)
    else
      query = if branch, do: Map.put(params, "branch", branch), else: params

      "/admin/organizations/#{org}/network" <>
        if(query == %{}, do: "", else: "?" <> Plug.Conn.Query.encode(query))
    end
  end

  @impl true
  def mount(_, session, socket) do
    peer = if connected?(socket), do: get_connect_info(socket, :peer_data)

    {:ok,
     assign(socket,
       browser: session["workplace_browser"],
       ip: peer && peer.address,
       status: nil,
       undo_token: nil,
       undo_path: nil,
       current_path: nil,
       scope: 0,
       schedule_version: 0,
       data: nil
     )}
  end

  @impl true
  def handle_params(params, uri, socket) do
    location = URI.parse(uri)
    current_path = location.path <> if(location.query, do: "?" <> location.query, else: "")
    keep_undo = socket.assigns.undo_path == current_path

    params =
      case socket.assigns.live_action do
        action when is_map_key(@network_sections, action) ->
          Map.put(params, "section", @network_sections[action])

        :online_availability ->
          Map.put(params, "section", "availability")

        :settings_index ->
          Map.put(params, "section", :settings_index)

        _ ->
          params
      end

    {:noreply,
     socket
     |> assign(
       params: params,
       status: Phoenix.Flash.get(socket.assigns.flash, :info),
       current_path: current_path,
       undo_token: if(keep_undo, do: socket.assigns.undo_token),
       undo_path: if(keep_undo, do: socket.assigns.undo_path),
       scope: socket.assigns.scope + 1
     )
     |> clear_flash(:info)
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply, socket |> update(:schedule_version, &(&1 + 1)) |> refresh()}
  end

  def handle_info({:studio_saved, scope, token}, %{assigns: %{data: data}} = socket)
      when not is_nil(data) do
    cond do
      editor_context(socket.assigns).scope != scope ->
        {:noreply, socket}

      open_dialog?(data, socket.assigns.params) ->
        target = dialog_path(data, socket.assigns.params)

        {:noreply,
         socket
         |> assign(undo_token: token, undo_path: target)
         |> put_flash(:info, gettext("Сохранено."))
         |> push_patch(to: target, replace: true)}

      true ->
        {:noreply,
         socket
         |> assign(
           status: gettext("Сохранено."),
           undo_token: token,
           undo_path: socket.assigns.current_path
         )
         |> update(:schedule_version, &(&1 + 1))
         |> refresh()}
    end
  end

  def handle_info({:studio_saved, _scope, _token}, socket), do: {:noreply, socket}

  def handle_info({:studio_saved, scope}, socket),
    do: handle_info({:studio_saved, scope, nil}, socket)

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
      section: data.section,
      action: data.action
    }
  end

  defp authenticated?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "staff"))
  end

  defp refresh(socket) do
    if authenticated?(socket) do
      case load(socket.assigns.actor, socket.assigns.params, socket.assigns.live_action) do
        {:ok, data} ->
          enter(socket, data)

        {:error, reason} ->
          assign(socket, data: nil, status: error_message(reason))
      end
    else
      socket |> assign(data: nil) |> redirect(to: "/admin/sign-in")
    end
  end

  defp enter(%{assigns: %{live_action: :network_entry, params: params}} = socket, data) do
    branch = NetworkWorkspace.return_context(data.branch, params)

    target =
      cond do
        params["add_branch"] == "1" && data.org.mode != :master ->
          NetworkWorkspace.path(data.org.id, :branches, branch, %{"add_branch" => "1"})

        true ->
          NetworkWorkspace.landing(data.org, branch)
      end

    push_navigate(socket, to: target, replace: true)
  end

  defp enter(socket, %{org: %{mode: :master} = org, action: action, section: "branches"} = data)
       when action in [:network_branches, :settings] do
    push_navigate(socket,
      to: NetworkWorkspace.path(org.id, :settings, data.branch && data.branch.id),
      replace: true
    )
  end

  defp enter(
         %{assigns: %{live_action: :settings, params: params}} = socket,
         %{section: "team"} = data
       ) do
    push_navigate(socket,
      to: NetworkWorkspace.path(data.org.id, :team, if(params["branch"], do: data.branch.id)),
      replace: true
    )
  end

  defp enter(socket, %{section: "rules"} = data) do
    push_navigate(socket,
      to: availability_path(data.org.id, data.branch && data.branch.id),
      replace: true
    )
  end

  defp enter(socket, %{action: :network_promotions} = data) do
    case data.branch || List.first(data.working_branches) do
      nil ->
        assign(socket, data: nil, status: error_message(:forbidden))

      branch ->
        push_navigate(socket,
          to:
            path(
              data.org.id,
              "promotions",
              branch.id,
              Map.take(socket.assigns.params, ~w(add_promotion edit_promotion))
            ),
          replace: true
        )
    end
  end

  defp enter(socket, %{action: action} = data)
       when action in [:network_services, :network_service_categories] do
    rows = if action == :network_services, do: data.services, else: data.categories
    branch = data.branch || List.first(data.working_branches)

    if branch && Ritmica.Permissions.available?(data.org, :edit_branch) &&
         Enum.all?(rows, & &1.unified) do
      section = if action == :network_services, do: "services", else: "categories"

      params =
        Map.take(
          socket.assigns.params,
          ~w(service edit_category delete_category add_category add_service copy_service category q)
        )

      push_navigate(socket, to: path(data.org.id, section, branch.id, params), replace: true)
    else
      assign(socket, data: data)
    end
  end

  defp enter(socket, data), do: assign(socket, data: data)

  defp load(actor, %{"org" => raw, "section" => section} = params, action) do
    org_id = id(raw)

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{id: ^org_id} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <- allowed_section?(org, section, action),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         {:ok, branch} <- choose(branches, params["branch"], action),
         working_branches = branches,
         {:ok, branches} <-
           if(directory_scope(action) == :member,
             do: {:ok, branches},
             else: Organizations.list_branches(actor, org_id, directory_scope(action))
           ),
         {:ok, location} <- catalog_location(action, branches, params["location"]),
         {:ok, details} <-
           load_section(
             actor,
             org_id,
             section,
             branch,
             Map.put(params, "location", location),
             action
           ) do
      {:ok,
       Map.merge(details, %{
         org: org,
         section: section,
         action: action,
         working_branches: working_branches,
         branches: branches,
         branch: branch
       })}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  def availability_path(org, branch) do
    "/admin/organizations/#{org}/online-booking/availability" <>
      if(branch, do: "?branch=#{branch}", else: "")
  end

  def network?(action), do: Map.has_key?(@network_sections, action)

  defp directory_scope(:network_branches), do: :manage_branches
  defp directory_scope(:network_promotions), do: :shared_promotions

  defp directory_scope(action) when action in [:network_services, :network_service_categories],
    do: :network_catalog

  defp directory_scope(_), do: :member

  def allowed_section?(org, "branches", :network_entry),
    do:
      org.role == :owner || Ritmica.Permissions.available?(org, :network_catalog) ||
        NetworkWorkspace.reports?(org) || Ritmica.Permissions.available?(org, :network_customers) ||
        Ritmica.Permissions.available?(org, :network_records) ||
        allowed_section?(org, :settings_index, :settings)

  def allowed_section?(org, :settings_index, _),
    do: RitmicaWeb.BranchSettingsNavigation.groups(org, nil) != []

  def allowed_section?(org, "branches", :network_branches),
    do: Ritmica.Permissions.available?(org, :manage_branches)

  def allowed_section?(org, "profile", :network_profile),
    do: Ritmica.Permissions.available?(org, :edit_organization)

  def allowed_section?(org, "loyalty/promotions", :network_promotions),
    do: :crm in org.enabled_blocks and Ritmica.Permissions.available?(org, :shared_promotions)

  def allowed_section?(org, "team/roles", :network_roles),
    do: Map.get(org, :policy_admin, false)

  def allowed_section?(org, section, action)
      when action in [:network_services, :network_service_categories],
      do:
        @network_sections[action] == section and
          Ritmica.Permissions.available?(org, :network_catalog)

  def allowed_section?(org, section, action) when is_map_key(@network_sections, action),
    do: org.role == :owner and @network_sections[action] == section

  def allowed_section?(org, "availability", :online_availability), do: org.role == :owner
  def allowed_section?(org, "rules", :settings), do: org.role == :owner
  def allowed_section?(org, "team", :settings), do: org.role == :owner

  def allowed_section?(org, "promotions", :settings),
    do: :crm in org.enabled_blocks && Ritmica.Permissions.available?(org, :crm)

  def allowed_section?(org, section, _), do: List.keymember?(sections(org), section, 0)

  defp choose(items, nil, action)
       when action in [:network_settings, :network_profile, :network_team, :network_roles],
       do: {:ok, List.first(items)}

  defp choose(items, raw, action) when is_map_key(@network_sections, action),
    do: {:ok, NetworkWorkspace.source(items, raw)}

  defp choose(_items, nil, :online_availability), do: {:ok, nil}
  defp choose(items, nil, _), do: {:ok, List.first(items)}
  defp choose(items, raw, _), do: Access.found(Enum.find(items, &(&1.id == id(raw))))

  defp catalog_location(:network_services, branches, raw) when raw not in [nil, ""],
    do: Access.found(NetworkWorkspace.source(branches, raw))

  defp catalog_location(_, _, _), do: {:ok, nil}

  defp load_section(actor, org, "services/categories", _, _, :network_service_categories) do
    with {:ok, categories} <- Ritmica.Catalog.list_categories(actor, org),
         do: {:ok, %{categories: categories}}
  end

  defp load_section(_, _, "categories", nil, _, _), do: {:ok, %{categories: []}}

  defp load_section(actor, org, "categories", branch, _, _) do
    with {:ok, categories} <-
           Ritmica.Catalog.branch_categories(actor, org, branch.id, include_hidden: true),
         do: {:ok, %{categories: categories}}
  end

  defp load_section(actor, org, section, branch, _, action)
       when section in ["promotions", "loyalty/promotions"] do
    with {:ok, rows} <-
           Ritmica.Promotions.list(actor, org, if(network?(action), do: nil, else: branch.id)),
         do: {:ok, %{promotions: rows}}
  end

  defp load_section(actor, org, "team/roles", _, _, :network_roles),
    do: Ritmica.Identity.role_settings(actor, org)

  defp load_section(actor, org, "team", _, _, :network_team), do: TeamSection.load(actor, org)

  defp load_section(actor, org, "payments", _, _, :network_payments),
    do: RulesSection.load(actor, org)

  defp load_section(actor, org, "schedule", branch, params, _),
    do: ScheduleSection.load(actor, org, branch, params)

  defp load_section(actor, org, "services", _, params, :network_services),
    do: CatalogSection.load_network(actor, org, params, params["location"])

  defp load_section(actor, org, "services", branch, params, _),
    do: CatalogSection.load_branch(actor, org, branch, params)

  defp load_section(actor, org, "branches", _, %{"edit_branch" => raw}, :network_branches),
    do: load_branch(actor, org, id(raw))

  defp load_section(actor, org, "branches", %{id: id}, _, :settings),
    do: load_branch(actor, org, id)

  defp load_section(_, _, _, _, _, _), do: {:ok, %{}}

  defp load_branch(actor, org, id) do
    with {:ok, profile} <- Organizations.get_branch(actor, org, id, :branch_settings),
         {:ok, paths} <- Ritmica.Publication.branch_paths(actor, org),
         {:ok, spaces} <- Ritmica.Spaces.list_spaces(actor, org, id, include_archived: true),
         {:ok, services} <- Ritmica.Catalog.branch_service_definitions(actor, org, id),
         {:ok, categories} <-
           Ritmica.Catalog.branch_categories(actor, org, id, include_hidden: true),
         do:
           {:ok,
            %{
              branch_profile: profile,
              branch_paths: paths,
              spaces: spaces,
              space_services: services,
              space_categories: categories
            }}
  end

  defp command(
         "promotion-visibility",
         %{"id" => i, "visible" => v},
         %{assigns: %{actor: actor, data: %{section: "promotions"} = d}} = socket
       )
       when v in ["true", "false"] do
    status =
      case Ritmica.LoyaltyScope.visibility(
             actor,
             d.org.id,
             d.branch.id,
             Ritmica.Promotions,
             id(i),
             v == "true"
           ) do
        {:ok, _} -> gettext("Сохранено.")
        {:error, e} -> error_message(e)
      end

    {:noreply, socket |> assign(status: status) |> refresh()}
  end

  defp command("retry", _, socket), do: {:noreply, socket |> assign(status: nil) |> refresh()}

  defp command(
         "undo-studio",
         %{"token" => token},
         %{assigns: %{undo_token: token, actor: actor, data: %{org: org}}} = socket
       ) do
    case Ritmica.Undo.apply(actor, org.id, token) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(status: gettext("Действие отменено."), undo_token: nil, undo_path: nil)
         |> refresh()}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           status: RitmicaWeb.AdminFields.undo_message(reason),
           undo_token: nil,
           undo_path: nil
         )}
    end
  end

  defp command("undo-studio", _, socket), do: {:noreply, socket}

  defp command(
         "team-filters",
         params,
         %{assigns: %{data: data, live_action: :network_team}} = socket
       ) do
    query =
      params
      |> TeamSection.filters(data.org.role_policies)
      |> Map.reject(fn {k, v} ->
        v == "" or {k, v} == {"team_status", "active"}
      end)

    branch = NetworkWorkspace.return_context(data.branch, socket.assigns.params)

    {:noreply,
     push_patch(socket,
       to: NetworkWorkspace.path(data.org.id, :team, branch, query),
       replace: true
     )}
  end

  defp command("filters", params, %{assigns: %{data: data, live_action: :settings}} = socket) do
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

  defp command(
         "filters",
         params,
         %{assigns: %{data: data, live_action: :network_services}} = socket
       ) do
    query = %{"q" => search(params["q"]), "category" => id(params["category"]) || ""}

    query =
      if location = id(params["location"]), do: Map.put(query, "location", location), else: query

    branch = NetworkWorkspace.return_context(data.branch, socket.assigns.params)

    {:noreply,
     push_patch(socket,
       to: NetworkWorkspace.path(data.org.id, :services, branch, query),
       replace: true
     )}
  end

  defp command(
         "delete-category",
         %{"revision" => revision},
         %{
           assigns: %{
             data: %{section: section} = data,
             actor: actor,
             params: %{"delete_category" => key} = params
           }
         } = socket
       )
       when section in ["categories", "services/categories"] do
    branch = if section == "categories", do: data.branch.id

    status =
      case Ritmica.Catalog.delete_category(actor, data.org.id, branch, id(key), revision) do
        {:ok, _} ->
          gettext("Категория удалена.")

        {:error, :category_in_use} ->
          gettext("В категории есть услуги. Сначала перенесите их в другую категорию.")

        {:error, :category_in_form} ->
          gettext("Категория используется в форме записи. Сначала измените настройки формы.")

        {:error, reason} ->
          error_message(reason)
      end

    {:noreply,
     socket
     |> put_flash(:info, status)
     |> push_patch(to: dialog_path(data, params), replace: true)}
  end

  defp command(
         "move-category",
         %{"source" => source, "target" => target},
         %{
           assigns: %{
             live_action: :settings,
             data: %{section: "categories", branch: %{id: branch}} = data,
             actor: actor
           }
         } =
           socket
       ) do
    status =
      case Ritmica.Catalog.move_branch_category(
             actor,
             data.org.id,
             branch,
             id(source),
             id(target)
           ) do
        {:ok, _} -> gettext("Порядок сохранён.")
        {:error, reason} -> error_message(reason)
      end

    {:noreply, socket |> assign(status: status) |> refresh()}
  end

  defp command(
         "branch-visibility",
         %{"id" => item, "visible" => visible},
         %{
           assigns: %{
             live_action: :settings,
             data: %{section: section, branch: %{id: branch}} = data,
             actor: actor
           }
         } = socket
       )
       when section in ["categories", "services"] and visible in ["true", "false"] do
    kind = if section == "categories", do: :category, else: :service

    status =
      case Ritmica.Catalog.set_branch_visibility(
             actor,
             data.org.id,
             branch,
             kind,
             id(item),
             visible == "true"
           ) do
        {:ok, _} -> gettext("Сохранено.")
        {:error, reason} -> error_message(reason)
      end

    {:noreply, socket |> assign(status: status) |> refresh()}
  end

  defp command(_, _, socket), do: {:noreply, refresh(socket)}

  defp search(text) when is_binary(text), do: String.slice(text, 0, 160)
  defp search(_), do: ""

  def error_message(:dependent_services),
    do: gettext("Сначала перенесите общие услуги и услуги других филиалов в другую категорию.")

  def error_message(:dependent_assignments),
    do:
      gettext(
        "Проверьте назначения исполнителей, пространства и типы продуктов в других филиалах."
      )

  def error_message(:local_category),
    do: gettext("Сначала сделайте категорию общей или выберите общую категорию.")

  def error_message(:shared_terms),
    do:
      gettext(
        "Для общей услуги нужна одна цена в рублях и одинаковая длительность у всех исполнителей."
      )

  def error_message(:legacy_catalog),
    do: gettext("Сначала согласуйте расхождения прежнего каталога.")

  def error_message(:stale_editor),
    do: gettext("Данные изменились. Обновите страницу и проверьте изменения перед сохранением.")

  def error_message(:review_assignments),
    do: gettext("Назначения или записи изменились. Проверьте их перед подтверждением.")

  def error_message(:block_disabled), do: gettext("Модуль отключён.")
  def error_message(:forbidden), do: gettext("Нет доступа к разделу или операции.")
  def error_message(:not_found), do: gettext("Выбранный объект недоступен.")

  def error_message(:weak_password),
    do: gettext("Начальный пароль должен содержать минимум 12 символов.")

  def error_message(:invalid_code), do: gettext("Проверьте код или запросите новый.")
  def error_message(:rate_limited), do: gettext("Повторите запрос позже.")

  def error_message(:strong_confirmation_required),
    do: gettext("Для снятия смены нужен код из письма.")

  def error_message(:invalid_branch_grants), do: gettext("Выберите филиалы для этой роли.")

  def error_message(:performer_already_invited),
    do: gettext("Для этой карточки уже есть действующее приглашение.")

  def error_message(:performer_already_linked),
    do: gettext("У этого исполнителя уже связан другой аккаунт.")

  def error_message(:already_member), do: gettext("У получателя уже есть доступ.")
  def error_message(:invalid_email), do: gettext("Введите адрес в формате name@example.com.")

  def error_message(:cross_branch_reservation),
    do: gettext("В расчёт входит бронь из филиала вне ваших полномочий.")

  def error_message(_), do: gettext("Проверьте данные операции.")

  defp open_dialog?(data, params) do
    (data.action in [:network_team, :network_roles] and
       Enum.any?(
         ~w(edit_performer edit_member dismiss_performer dismiss_member revoke_invite edit_role),
         &Map.has_key?(params, &1)
       )) or
      Enum.any?(create_actions(data), fn {_, key} -> params[key] == "1" end) or
      Map.has_key?(params, "edit_branch") or
      Map.has_key?(params, "edit_promotion") or
      (data.section == "services" and Map.has_key?(params, "service")) or
      (data.section in ["services/categories", "categories"] and
         Map.has_key?(params, "edit_category"))
  end

  def dialog_path(data, params, key \\ nil, value \\ "1") do
    query = Map.take(params, ~w(q category location team_q team_role team_branch team_status))
    query = if key, do: Map.put(query, key, value), else: query

    builder = if network?(data.action), do: &NetworkWorkspace.path/4, else: &path/4

    builder.(
      data.org.id,
      data.section,
      NetworkWorkspace.return_context(data.branch, params),
      query
    )
  end

  defp create_actions(%{action: :network_branches}),
    do: [{gettext("Добавить филиал"), "add_branch"}]

  defp create_actions(%{action: :network_roles}), do: [{gettext("Создать роль"), "add_role"}]

  defp create_actions(%{action: :network_team}),
    do: [{gettext("Добавить сотрудника"), "add_performer"}]

  defp create_actions(%{section: "services"}),
    do: [{gettext("Добавить услугу"), "add_service"}]

  defp create_actions(%{section: section}) when section in ["categories", "services/categories"],
    do: [{gettext("Добавить категорию"), "add_category"}]

  defp create_actions(%{section: "promotions", org: org}),
    do:
      if(Ritmica.Permissions.available?(org, :edit_branch),
        do: [{gettext("Добавить акцию"), "add_promotion"}],
        else: []
      )

  defp create_actions(_), do: []

  defp title("promotions"), do: gettext("Акции")
  defp title(:settings_index), do: gettext("Настройки")
  defp title(section), do: List.keyfind(localized_sections(), section, 0) |> elem(1)
end
