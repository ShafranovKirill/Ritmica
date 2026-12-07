defmodule RitmicaWeb.StaffProfileLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  alias Ritmica.{Catalog, Organizations, Permissions, StaffDirectoryProfile}

  alias RitmicaWeb.{
    AdminFields,
    JournalComponents,
    JournalPaths,
    NetworkWorkspace,
    WorkplaceLayout,
    WorkplaceScope
  }

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, profile: nil, error: nil)}

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, load(socket, params)}

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    if WorkplaceScope.authenticated?(socket),
      do: {:noreply, load(socket, socket.assigns.params)},
      else: {:noreply, redirect(socket, to: "/admin/sign-in")}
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

    with true <- WorkplaceScope.authenticated?(socket),
         {:ok, org_id} <- WorkplaceScope.id_param(params["org"]),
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
      requested = if params["tab"] == "online", do: "services", else: params["tab"]
      tab = if List.keymember?(tabs, requested, 0), do: requested, else: "info"

      page =
        case WorkplaceScope.id_param(params["page"]) do
          {:ok, n} when n <= 100_000 -> n
          _ -> 1
        end

      period = if params["period"] == "past", do: :past, else: :upcoming

      result =
        case tab do
          "services" ->
            StaffDirectoryProfile.services(actor, org_id, scope, profile.person.id)

          "visits" ->
            StaffDirectoryProfile.visits(actor, org_id, scope, profile.person.id, period, page)

          _ ->
            {:ok, nil}
        end

      case result do
        {:ok, data} ->
          assign(socket,
            tab: tab,
            tabs: tabs,
            org: org,
            branches: branches,
            branch: branch,
            profile: profile,
            performers: performers,
            target: target,
            content: data,
            page: page,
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

  defp sidebar_performers(_, _, :network), do: {:ok, []}
  defp sidebar_performers(actor, org, id), do: Catalog.branch_performers(actor, org, id)

  defp unavailable(socket), do: assign(socket, error: gettext("Сотрудник недоступен"))

  defp tabs(profile, org) do
    for {key, label, enabled} <- [
          {"info", gettext("Информация"), true},
          {"visits", gettext("Записи"), profile.person && Permissions.available?(org, :journal)},
          {"services", gettext("Услуги"),
           profile.person && Permissions.available?(org, :catalog)},
          {"schedule", gettext("Расписание"),
           profile.person && !profile.dismissed_at && profile.branches != [] &&
             Permissions.available?(org, :schedule)}
        ],
        enabled,
        do: {key, label}
  end

  defp path(assigns, tab, opts \\ %{}) do
    params = Map.put(opts, "tab", tab)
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
      "/admin/organizations/#{assigns.org.id}/branches/#{assigns.branch.id}/staff/#{id}?" <>
        Plug.Conn.Query.encode(params)
    end
  end
end
