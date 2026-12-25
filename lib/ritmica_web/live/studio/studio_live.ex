defmodule RitmicaWeb.StudioLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [id: 1]

  alias Ritmica.{Access, Organizations}
  alias RitmicaWeb.{NetworkWorkspace, PublicationNavigation, WorkplaceScope}
  alias __MODULE__.{BranchSection, CatalogSection, RulesSection, ScheduleSection, TeamSection}

  import RitmicaWeb.StudioErrors
  import RitmicaWeb.StudioNavigation, except: [allowed_section?: 3]
  @network_sections network_sections()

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
       staff_photo_topic: nil,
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

        :settings ->
          case params do
            %{"section" => "locations"} -> Map.put(params, "section", "branches")
            _ -> params
          end

        _ ->
          params
      end

    if socket.assigns.live_action in [:settings_index, :network_settings] && socket.assigns.data &&
         socket.assigns.data.action == socket.assigns.live_action &&
         Map.delete(socket.assigns.params, "q") == Map.delete(params, "q") do
      {:noreply, assign(socket, params: params, current_path: current_path)}
    else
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
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply,
     socket
     |> assign(undo_token: nil, undo_path: nil)
     |> update(:scope, &(&1 + 1))
     |> update(:schedule_version, &(&1 + 1))
     |> refresh()}
  end

  def handle_info({:staff_photo_changed, _}, socket), do: {:noreply, refresh(socket)}

  def handle_info(
        {:studio_setup_branch_saved, scope, branch, token},
        %{assigns: %{data: data}} = socket
      )
      when is_map(data) do
    with %{scope: ^scope, setup_branch_creation: true} <- editor_context(socket.assigns) do
      target = NetworkWorkspace.path(data.org.id, :branches, branch, %{"via" => "setup"})

      {:noreply,
       socket
       |> assign(undo_token: token, undo_path: target)
       |> put_flash(:info, gettext("Локация создана."))
       |> push_patch(to: target, replace: true)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_info({:studio_setup_branch_saved, _, _, _}, socket), do: {:noreply, socket}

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
      is_nil(socket.assigns.data) and event != "retry" -> {:noreply, refresh(socket)}
      true -> command(event, params, socket)
    end
  end

  defp editor_context(%{
         data: data,
         scope: scope,
         actor: actor,
         work_token: token,
         params: params
       }) do
    %{
      scope: to_string(scope),
      actor: actor,
      token: token,
      org: data.org.id,
      booking_english: data.org[:booking_english],
      section: data.section,
      action: data.action,
      setup_branch_creation:
        data.action == :network_branches && params["add_branch"] == "1" &&
          RitmicaWeb.SetupNavigation.active?(data.org, params)
    }
  end

  defp refresh(socket) do
    case load(socket.assigns.actor, socket.assigns.params, socket.assigns.live_action) do
      {:ok, data} ->
        enter(socket, data)

      {:error, reason} ->
        assign(socket, data: nil, status: error_message(reason))
    end
  end

  defp enter(%{assigns: %{live_action: :network_entry, params: params}} = socket, data) do
    branch = NetworkWorkspace.return_context(data.branch, params)
    entry = data.branch && WorkplaceScope.branch_entry_path(data.org, data.branch.id, params)

    target =
      cond do
        params["add_branch"] == "1" && data.org.mode != :master ->
          NetworkWorkspace.path(data.org.id, :branches, branch, %{"add_branch" => "1"})

        entry ->
          entry

        data.branch ->
          "/panel/companies/#{data.org.id}"

        true ->
          NetworkWorkspace.landing(data.org, branch)
      end

    push_navigate(socket, to: target, replace: true)
  end

  defp enter(
         %{assigns: %{params: %{"via" => via}}} = socket,
         %{
           org: %{mode: :master, role: :owner},
           action: :settings,
           section: "branches",
           branch_profile: %{}
         } = data
       )
       when via in ["booking", "settings", "setup"],
       do: assign(socket, data: data)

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
      to: availability_path(data.org.id, data.branch && data.branch.id, %{"via" => "settings"}),
      replace: true
    )
  end

  defp enter(socket, %{action: :network_promotions} = data) do
    case data.branch do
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
    all_unified =
      if action == :network_services,
        do: data.all_unified,
        else: Enum.all?(data.categories, & &1.unified)

    branch = data.branch

    if branch && Ritmica.Permissions.available?(data.org, :edit_branch) &&
         all_unified do
      section = if action == :network_services, do: "services", else: "categories"

      params =
        Map.take(
          socket.assigns.params,
          ~w(service service_info tab via from_card edit_category delete_category add_category add_service copy_service category q)
        )

      push_navigate(socket, to: path(data.org.id, section, branch.id, params), replace: true)
    else
      assign(socket, data: data)
    end
  end

  defp enter(socket, data) do
    topic = if data.section == "team", do: "staff-photo:#{data.org.id}"

    if connected?(socket) && topic != socket.assigns.staff_photo_topic do
      if socket.assigns.staff_photo_topic,
        do: Phoenix.PubSub.unsubscribe(Ritmica.PubSub, socket.assigns.staff_photo_topic)

      if topic, do: Phoenix.PubSub.subscribe(Ritmica.PubSub, topic)
    end

    assign(socket, data: data, staff_photo_topic: topic)
  end

  defp load(actor, %{"org" => raw, "section" => section} = params, action) do
    org_id = id(raw)

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{id: ^org_id} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <- allowed_section?(org, section, action),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         {:ok, branch} <- choose_workspace(actor, org_id, branches, params, action),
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
             if(action == :network_team, do: {org, branches}, else: org_id),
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
         branch: branch,
         workspace_branch: branch
       })}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp directory_scope(:network_branches), do: :manage_branches
  defp directory_scope(:network_promotions), do: :shared_promotions

  defp directory_scope(action) when action in [:network_services, :network_service_categories],
    do: :network_catalog

  defp directory_scope(_), do: :member

  def allowed_section?(org, :settings_index, _),
    do: RitmicaWeb.BranchSettingsNavigation.groups(org, nil) != []

  def allowed_section?(org, section, action),
    do: RitmicaWeb.StudioNavigation.allowed_section?(org, section, action)

  defp choose_workspace(actor, org, branches, params, action) do
    if action == :online_availability or
         (action == :network_payments and params["via"] in ["booking", "settings"]) do
      case RitmicaWeb.PublicationNavigation.resolve(actor, org, branches, params) do
        {:ok, id} -> Access.found(Enum.find(branches, &(&1.id == id)))
        {:error, :choose_location} -> {:ok, nil}
        error -> error
      end
    else
      choose(branches, params["branch"], action)
    end
  end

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

  defp load_section(actor, {org, branches}, "team", _, params, :network_team),
    do: TeamSection.load(actor, org, branches, params)

  defp load_section(_, _, "payments", _, %{"via" => via}, :network_payments)
       when via in ["booking", "settings"], do: {:ok, %{}}

  defp load_section(actor, org, "payments", _, _, :network_payments),
    do: RulesSection.load(actor, org)

  defp load_section(actor, org, "schedule", branch, params, _),
    do: ScheduleSection.load(actor, org, branch, params)

  defp load_section(actor, org, "services", _, params, :network_services),
    do: CatalogSection.CatalogRead.load_network(actor, org, params, params["location"])

  defp load_section(actor, org, "services", branch, params, _),
    do: CatalogSection.CatalogRead.load_branch(actor, org, branch, params)

  defp load_section(
         actor,
         org,
         "branches",
         _,
         %{"edit_branch" => raw, "panel" => "spaces"},
         :network_branches
       ),
       do: load_spaces(actor, org, id(raw))

  defp load_section(actor, org, "spaces", %{id: id}, _, :settings),
    do: load_spaces(actor, org, id)

  defp load_section(actor, org, "branches", _, %{"edit_branch" => raw}, :network_branches),
    do: load_branch(actor, org, id(raw))

  defp load_section(actor, org, "branches", %{id: id}, _, :settings),
    do: load_branch(actor, org, id)

  defp load_section(_, _, _, _, _, _), do: {:ok, %{}}

  defp load_branch(actor, org, id) do
    with {:ok, profile} <- Organizations.get_branch(actor, org, id, :branch_settings),
         {:ok, paths} <- Ritmica.Publication.branch_paths(actor, org),
         {:ok, people} <-
           if(profile.can_edit_works,
             do: Ritmica.Catalog.branch_performers(actor, org, id),
             else: {:ok, []}
           ),
         do: {:ok, %{branch_profile: profile, branch_paths: paths, portfolio_people: people}}
  end

  defp load_spaces(actor, org, id) do
    with {:ok, profile} <- Organizations.get_branch(actor, org, id, :branch_settings),
         {:ok, spaces} <- Ritmica.Spaces.list_spaces(actor, org, id, include_archived: true),
         {:ok, services} <- Ritmica.Catalog.branch_service_definitions(actor, org, id),
         {:ok, categories} <-
           Ritmica.Catalog.branch_categories(actor, org, id, include_hidden: true),
         do:
           {:ok,
            %{
              branch_profile: profile,
              editing_spaces: true,
              spaces: spaces,
              space_services: services,
              space_categories: categories
            }}
  end

  defp command(
         "booking-language",
         %{"value" => value},
         %{
           assigns: %{actor: actor, data: %{section: "languages", org: %{role: :owner} = org}}
         } = socket
       )
       when value in ["true", "false"] do
    case Organizations.set_booking_english(actor, org.id, value == "true") do
      {:ok, _} -> {:noreply, socket |> assign(status: gettext("Сохранено.")) |> refresh()}
      _ -> {:noreply, assign(socket, status: gettext("Не удалось сохранить настройки."))}
    end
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
      |> Map.merge(Map.take(socket.assigns.params, ["via"]))
      |> Map.merge(PublicationNavigation.booking_return_params(socket.assigns.params))

    branch = NetworkWorkspace.return_context(data.branch, socket.assigns.params)

    {:noreply,
     push_patch(socket,
       to: NetworkWorkspace.path(data.org.id, :team, branch, query),
       replace: true
     )}
  end

  defp command(
         "search-settings",
         %{"q" => raw},
         %{assigns: %{data: %{section: :settings_index}}} = socket
       ) do
    query = settings_query(raw)
    target = settings_search_path(socket.assigns.current_path, query)

    if socket.assigns.current_path == target do
      {:noreply, socket}
    else
      {:noreply, push_patch(socket, to: target, replace: true)}
    end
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

    query =
      query
      |> Map.merge(Map.take(socket.assigns.params, ~w(via add_shift setup_service)))
      |> Map.merge(PublicationNavigation.booking_return_params(socket.assigns.params))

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
      query
      |> Map.merge(Map.take(socket.assigns.params, ["via"]))
      |> Map.merge(PublicationNavigation.booking_return_params(socket.assigns.params))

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

  defp settings_query(text), do: text |> search() |> String.trim()

  defp settings_search_path(current_path, query) do
    uri = URI.parse(current_path)
    params = URI.decode_query(uri.query || "")
    params = if query == "", do: Map.delete(params, "q"), else: Map.put(params, "q", query)
    URI.to_string(%{uri | query: if(map_size(params) > 0, do: URI.encode_query(params))})
  end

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

  defp create_actions(%{action: :network_branches}),
    do: [{gettext("Добавить локацию"), "add_branch"}]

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
  defp title("languages"), do: gettext("Языки")
  defp title(:settings_index), do: gettext("Настройки")
  defp title(section), do: List.keyfind(localized_sections(), section, 0) |> elem(1)
end
