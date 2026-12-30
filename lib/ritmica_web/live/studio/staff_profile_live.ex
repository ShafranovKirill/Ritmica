defmodule RitmicaWeb.StaffProfileLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.NavigationItems
  use Phoenix.LiveView, log: false

  alias Ritmica.{Catalog, Organizations, Permissions, StaffDirectoryProfile}

  alias RitmicaWeb.{
    AdminFields,
    JournalComponents,
    JournalPaths,
    NetworkWorkspace,
    PublicationNavigation,
    WorkplaceLayout,
    WorkplaceScope
  }

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, profile: nil, error: nil, photo_topic: nil, photo_status: nil)}

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, load(socket, params)}

  @impl true
  def handle_info({:studio_saved, _}, socket),
    do: {:noreply, push_patch(socket, to: path(socket.assigns, socket.assigns.tab))}

  def handle_info(:workplace_access_changed, socket) do
    {:noreply, load(socket, socket.assigns.params)}
  end

  def handle_info({:staff_photo_changed, performer_id}, socket) do
    case socket.assigns.profile do
      %{person: %{id: ^performer_id}} -> {:noreply, load(socket, socket.assigns.params)}
      _ -> {:noreply, socket}
    end
  end

  defp follow_photo(socket, org, person) do
    topic = if person, do: "staff-photo:#{org}:#{person.id}"

    if connected?(socket) && topic != socket.assigns.photo_topic do
      if socket.assigns.photo_topic,
        do: Phoenix.PubSub.unsubscribe(Ritmica.PubSub, socket.assigns.photo_topic)

      if topic, do: Phoenix.PubSub.subscribe(Ritmica.PubSub, topic)
    end

    status =
      with %{id: performer_id} <- person,
           {:ok, %{pending: %{status: state}}} <-
             Ritmica.Media.status(socket.assigns.actor, org, performer_id) do
        state
      else
        _ -> nil
      end

    assign(socket, photo_topic: topic, photo_status: status)
  end

  defp load(socket, params) do
    actor = socket.assigns.actor
    network = socket.assigns.live_action in [:network_profile, :network_member]
    member? = socket.assigns.live_action == :network_member

    socket =
      assign(socket,
        params: params,
        network: network,
        profile: nil,
        org: nil,
        branch: nil,
        branches: [],
        performers: []
      )

    with {:ok, org_id} <- WorkplaceScope.id_param(params["org"]),
         {:ok, id} <-
           WorkplaceScope.id_param(params[if(member?, do: "member", else: "performer")]),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         branch = NetworkWorkspace.source(branches, params["branch"]),
         true <- network or !is_nil(branch),
         scope = if(network, do: :network, else: branch.id),
         target = {if(member?, do: :member, else: :performer), id},
         {:ok, profile} <- StaffDirectoryProfile.get(actor, org_id, scope, target),
         {:ok, performers} <- sidebar_performers(actor, org_id, scope) do
      tabs = tabs(profile, org)

      requested =
        case params do
          %{"action" => "edit"} -> "info"
          %{"tab" => "online"} -> "services"
          _ -> params["tab"]
        end

      tab = if List.keymember?(tabs, requested, 0), do: requested, else: "info"

      page =
        case WorkplaceScope.id_param(params["page"]) do
          {:ok, n} when n <= 100_000 -> n
          _ -> 1
        end

      period = if params["period"] == "past", do: :past, else: :upcoming

      result =
        case tab do
          "personnel" ->
            Ritmica.StaffPersonnel.read(actor, org_id, scope, target)

          "services" ->
            StaffDirectoryProfile.services(actor, org_id, scope, profile.person.id, page)

          "visits" ->
            StaffDirectoryProfile.visits(actor, org_id, scope, profile.person.id, period, page)

          _ ->
            {:ok, nil}
        end

      case result do
        {:ok, data} ->
          edit =
            if org.role == :owner && is_nil(profile.dismissed_at) && params["action"] == "edit" do
              {:ok, team} = Ritmica.TeamDirectory.editor(actor, org_id)

              m =
                if profile.person,
                  do: team.members_by_account[profile.person.account_id],
                  else:
                    Enum.find_value(team.standalone_members, fn {m, _} -> if m.id == id, do: m end)

              %{
                data: Map.merge(team, %{org: org, branches: branches}),
                member: m,
                pending: profile.person && team.pending_by_performer[id],
                context: %{
                  actor: actor,
                  org: org_id,
                  token: socket.assigns.work_token,
                  booking_english: org.booking_english,
                  scope: "card",
                  section: "team",
                  action: :network_team
                }
              }
            end

          socket
          |> follow_photo(org.id, profile.person)
          |> assign(
            edit: edit,
            dismissal_error: nil,
            tab: tab,
            tabs: tabs,
            org: org,
            branches: branches,
            branch: branch,
            profile: profile,
            performers: performers,
            target: target,
            content: data,
            page: if(tab in ["visits", "services"], do: data.page, else: page),
            period: period,
            error: nil
          )

        _ ->
          unavailable(socket)
      end
    else
      _ -> unavailable(socket)
    end
  end

  @impl true
  def handle_event("dismiss-staff", _, %{assigns: a} = socket) do
    with {:ok, _} <- Ritmica.Identity.dismiss_staff(a.actor, a.org.id, a.target) do
      {:noreply, push_patch(socket, to: path(a, "info"))}
    else
      {:error, reason} -> {:noreply, assign(socket, dismissal_error: reason)}
      _ -> {:noreply, RitmicaWeb.WorkplaceAuth.expired(socket)}
    end
  end

  defp back_path(a) do
    if RitmicaWeb.SetupNavigation.active?(a.org, a.params) do
      RitmicaWeb.SetupNavigation.path(a.org.id, a.branch && a.branch.id)
    else
      case RitmicaWeb.EntityTrail.pop(a.actor, a.org, a.params) do
        {:service, path} -> path
        _ -> team_path(a)
      end
    end
  end

  defp team_path(%{network: true} = a) do
    return = PublicationNavigation.booking_return_params(a.params)

    if a.branch && return != %{} && PublicationNavigation.enabled?(a.org) do
      PublicationNavigation.booking_return_path(a.org.id, a.branch.id, a.params)
    else
      NetworkWorkspace.path(
        a.org.id,
        :team,
        NetworkWorkspace.return_context(a.branch, a.params),
        Map.take(a.params, ~w(team_q team_role team_branch team_status via))
      )
    end
  end

  defp team_path(a), do: "/panel/companies/#{a.org.id}/locations/#{a.branch.id}/work-schedule"

  defp sidebar_performers(_, _, :network), do: {:ok, []}
  defp sidebar_performers(actor, org, id), do: Catalog.branch_performers(actor, org, id)

  defp unavailable(socket), do: assign(socket, error: gettext("Сотрудник недоступен"))

  defp info_value(nil), do: "—"
  defp info_value(value), do: if(String.trim(value) == "", do: "—", else: value)

  defp tabs(profile, org) do
    for {key, label, enabled} <- [
          {"info", NavigationItems.label(:info), true},
          {"notes", NavigationItems.label(:notes),
           profile.person && org.role == :owner && Permissions.available?(org, :notes)},
          {"personnel", NavigationItems.label(:personnel), org.role == :owner},
          {"visits", NavigationItems.label(:visits),
           profile.person && Permissions.available?(org, :journal)},
          {"services", NavigationItems.label(:services),
           profile.person && Permissions.available?(org, :catalog)},
          {"schedule", NavigationItems.label(:schedule),
           profile.person && !profile.dismissed_at && profile.branches != [] &&
             Permissions.available?(org, :schedule)}
        ],
        enabled,
        do: {key, label}
  end

  defp path(assigns, tab, opts \\ %{}) do
    params =
      assigns.params
      |> Map.take(~w(team_q team_role team_branch team_status via))
      |> Map.merge(PublicationNavigation.booking_return_params(assigns.params))
      |> Map.merge(opts)
      |> Map.put("tab", tab)

    {kind, id} = assigns.target

    if assigns.network do
      segment = if kind == :member, do: "team/members/#{id}", else: "team/#{id}"

      NetworkWorkspace.path(
        assigns.org.id,
        segment,
        NetworkWorkspace.return_context(assigns.branch, assigns.params),
        params
      )
    else
      "/panel/companies/#{assigns.org.id}/locations/#{assigns.branch.id}/staff/#{id}?" <>
        Plug.Conn.Query.encode(params)
    end
  end
end
