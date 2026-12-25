defmodule RitmicaWeb.SetupNavigation do
  @moduledoc false

  alias Ritmica.Permissions
  alias RitmicaWeb.{JournalPaths, NetworkWorkspace, PublicationNavigation, StudioNavigation}

  @context %{"via" => "setup"}

  def visible?(%{role: :owner} = org), do: Permissions.available?(org, :manage)
  def visible?(_), do: false

  def path(org, branch \\ nil) do
    "/panel/companies/#{org}?setup=1" <> if(branch, do: "&location=#{branch}", else: "")
  end

  def active?(org, params), do: visible?(org) and params["via"] == "setup"

  def target(org, branch, :location, _),
    do:
      StudioNavigation.network_path(
        org.id,
        branch && branch.id,
        Map.put(@context, "add_branch", "1")
      )

  def target(org, branch, :staff, %{performer_id: id}) when is_integer(id),
    do: NetworkWorkspace.path(org.id, :team, branch.id, @context)

  def target(org, branch, :staff, _),
    do: NetworkWorkspace.path(org.id, :team, branch.id, Map.put(@context, "add_performer", "1"))

  def target(org, branch, :category, _),
    do:
      NetworkWorkspace.path(
        org.id,
        "services/categories",
        branch.id,
        Map.put(@context, "add_category", "1")
      )

  def target(org, branch, :service, _),
    do: NetworkWorkspace.path(org.id, :services, branch.id, Map.put(@context, "add_service", "1"))

  def target(org, branch, :assignment, %{local_service_id: id, local_performer_id: staff})
      when is_integer(id) and is_integer(staff),
      do:
        StudioNavigation.path(
          org.id,
          "services",
          branch.id,
          Map.merge(@context, %{"performer" => staff, "setup_service" => id})
        )

  def target(org, branch, :assignment, %{shared_service_id: id}) when is_integer(id),
    do: NetworkWorkspace.path(org.id, :services, branch.id, Map.put(@context, "service", id))

  def target(org, branch, :assignment, %{unified_service_id: id}) when is_integer(id),
    do:
      StudioNavigation.path(org.id, "services", branch.id, Map.put(@context, "setup_service", id)) <>
        "#detail-service-#{id}"

  def target(org, branch, :assignment, _),
    do: StudioNavigation.path(org.id, "services", branch.id, @context)

  def target(org, branch, :window, _) do
    if JournalPaths.windows_enabled?() and Ritmica.WindowAccess.can_open?(org) do
      JournalPaths.journal_path(
        org.id,
        branch.id,
        Map.merge(@context, %{"mode" => "windows", "window" => "1"})
      )
    else
      JournalPaths.journal_path(org.id, branch.id, %{})
    end
  end

  def target(org, branch, :group, _),
    do: JournalPaths.journal_path(org.id, branch.id, Map.put(@context, "group_schedule", "1"))

  def target(org, branch, :shift, %{person: person, today: today}) do
    StudioNavigation.path(
      org.id,
      "schedule",
      branch.id,
      Map.merge(@context, %{
        "add_shift" => "1",
        "performer" => person,
        "day" => today
      })
    )
  end

  def target(org, branch, :appearance, _) do
    StudioNavigation.path(org.id, "branches", branch.id, @context) <>
      "#branch-photos-#{branch.id}"
  end

  def target(org, branch, :publication, _),
    do: PublicationNavigation.path(org.id, branch.id, @context)

  def target(org, nil, :workspace, _),
    do: StudioNavigation.path(org.id, :settings_index, nil)

  def target(org, branch, :journal, _),
    do: JournalPaths.journal_path(org.id, branch.id, %{})
end
