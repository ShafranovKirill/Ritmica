defmodule RitmicaWeb.WorkplaceSidebar do
  use Phoenix.Component

  alias Ritmica.Organizations

  attr(:actor, :integer, required: true)
  attr(:work_token, :any, default: nil)
  attr(:performers, :any, default: nil)
  attr(:selected_staff, :list, default: [])
  attr(:organization, :any, default: nil)
  attr(:journal_operator, :any, default: nil)
  attr(:journal_organizations, :any, default: nil)
  attr(:journal_preferences, :any, default: nil)
  attr(:branch, :any, required: true)
  attr(:branches, :list, required: true)
  attr(:section, :any, required: true)
  attr(:panel_section, :any, default: nil)
  attr(:journal_context, :map, default: %{})
  attr(:calendar_path, :string, default: nil)
  attr(:calendar_patch, :boolean, default: false)
  attr(:week_start, :any, default: nil)
  attr(:day, :any, default: nil)
  attr(:exchange, :boolean, default: false)
  attr(:network, :boolean, default: false)
  attr(:operator, :boolean, default: false)
  attr(:registry_paths, :map, default: %{})
  attr(:report_params, :map, default: %{})

  def sidebar(assigns) do
    assigns = workspace_context(assigns)

    ~H"""
    <%= if @branch && @organization && !@operator && !@network do %>
      <.live_component module={RitmicaWeb.BranchPanelLive} id="branch-panel-live" {assigns} />
    <% else %>
      <RitmicaWeb.SidebarContent.sidebar_contents {assigns} />
    <% end %>
    """
  end

  # The navigation, calendar and quick panel all use the same authorized
  # organization and member locations, independently of the page's data scope.
  defp workspace_context(%{operator: true} = assigns),
    do: assign(assigns, :choices, %{branches: [], others: []})

  defp workspace_context(%{organization: nil} = assigns),
    do:
      assign(assigns,
        branch: nil,
        branches: [],
        network: false,
        choices: %{branches: [], others: []}
      )

  defp workspace_context(%{actor: actor, organization: %{id: current}} = assigns) do
    organizations =
      case assigns.journal_organizations do
        orgs when is_list(orgs) ->
          orgs

        _ ->
          case Organizations.list_for_account(actor) do
            {:ok, orgs} -> orgs
            _ -> []
          end
      end

    case Enum.find(organizations, &(&1.id == current)) do
      nil ->
        assign(assigns,
          organization: nil,
          branch: nil,
          branches: [],
          choices: %{branches: [], others: []},
          network: false
        )

      organization ->
        # Every screen provides its current member-scoped location list.
        # Other companies are read once, as in the journal's fast path.
        branches = Enum.filter(assigns.branches, &(&1.organization_id == current))
        branch = assigns.branch && Enum.find(branches, &(&1.id == assigns.branch.id))

        others =
          for org <- organizations,
              org.id != current,
              {:ok, available} <- [Organizations.list_branches(actor, org.id)],
              org.role == :owner or available != [],
              do: {org, Enum.map(available, &Map.take(&1, [:id, :name, :organization_id]))}

        assign(assigns,
          organization: organization,
          branch: branch,
          branches: branches,
          choices: %{branches: branches, others: others},
          network: is_nil(branch) && branches == [] && assigns.network
        )
    end
  end
end
