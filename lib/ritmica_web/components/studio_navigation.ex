defmodule RitmicaWeb.StudioNavigation do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.NavigationItems
  alias RitmicaWeb.NetworkWorkspace
  defdelegate path(org, section, branch), to: RitmicaWeb.StudioPaths
  defdelegate path(org, section, branch, params), to: RitmicaWeb.StudioPaths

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

  def localized_sections(),
    do: [
      {"branches", NavigationItems.label(:branches)},
      {"spaces", NavigationItems.label(:spaces)},
      {"categories", NavigationItems.label(:categories)},
      {"services", NavigationItems.label(:services)},
      {"schedule", gettext("Смены и перерывы")}
    ]

  def sections(%{role: :owner}), do: localized_sections()

  def sections(%{role: :admin} = org) do
    for {key, label} <- localized_sections(),
        {section, permission} <- [
          {"branches", :edit_branch},
          {"spaces", :edit_branch},
          {"schedule", :schedule},
          {"services", :edit_branch},
          {"categories", :edit_branch}
        ],
        key == section and Ritmica.Permissions.available?(org, permission),
        do: {key, label}
  end

  def sections(_), do: []

  def network_path(org, branch, params \\ %{}) do
    if params["add_branch"] == "1" do
      NetworkWorkspace.path(org, :branches, branch, params)
    else
      query = if branch, do: Map.put(params, "branch", branch), else: params

      "/panel/companies/#{org}/network" <>
        if(query == %{}, do: "", else: "?" <> Plug.Conn.Query.encode(query))
    end
  end

  def availability_path(org, branch, params \\ %{}) do
    base = "/panel/companies/#{org}/online-booking/availability"
    query = if branch, do: Map.put(params, "branch", branch), else: params
    if query == %{}, do: base, else: base <> "?" <> Plug.Conn.Query.encode(query)
  end

  def network?(action), do: Map.has_key?(@network_sections, action)

  def allowed_section?(org, "branches", :network_entry),
    do: Ritmica.Permissions.available?(org, :member)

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

  def allowed_section?(%{mode: :master}, "spaces", _), do: false

  def allowed_section?(org, "availability", :online_availability), do: org.role == :owner

  def allowed_section?(org, "languages", :settings),
    do: org.role == :owner and :online_booking in org.enabled_blocks

  def allowed_section?(org, "rules", :settings), do: org.role == :owner
  def allowed_section?(org, "team", :settings), do: org.role == :owner

  def allowed_section?(org, "promotions", :settings),
    do: :crm in org.enabled_blocks && Ritmica.Permissions.available?(org, :crm)

  def allowed_section?(org, section, _), do: List.keymember?(sections(org), section, 0)

  def dialog_path(data, params, key \\ nil, value \\ "1") do
    query =
      params
      |> Map.take(~w(q category location team_q team_role team_branch team_status via))
      |> Map.merge(RitmicaWeb.PublicationNavigation.booking_return_params(params))

    query =
      if key,
        do: Map.put(query, key, value),
        else: Map.merge(query, RitmicaWeb.EntityTrail.editor_parent(params))

    builder = if network?(data.action), do: &NetworkWorkspace.path/4, else: &path/4

    builder.(
      data.org.id,
      data.section,
      NetworkWorkspace.return_context(data.branch, params),
      query
    )
  end

  def network_sections, do: @network_sections
end
