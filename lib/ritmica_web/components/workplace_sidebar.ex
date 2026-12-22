defmodule RitmicaWeb.WorkplaceSidebar do
  use Phoenix.Component
  attr(:actor, :integer, required: true)
  attr(:work_token, :any, default: nil)
  attr(:performers, :any, default: nil)
  attr(:selected_staff, :list, default: [])
  attr(:organization, :any, default: nil)
  attr(:journal_operator, :any, default: nil)
  attr(:journal_organizations, :any, default: nil)
  attr(:journal_preferences, :any, default: nil)
  attr(:branch, :any, default: nil)
  attr(:branches, :list, default: [])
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
    assigns = assign(assigns, :network, is_nil(assigns.branch) && assigns.network)

    ~H"""
    <%= if @branch && @organization && !@operator && !@network do %>
      <.live_component module={RitmicaWeb.BranchPanelLive} id="branch-panel-live" {assigns} />
    <% else %>
      <RitmicaWeb.SidebarContent.sidebar_contents {assigns} />
    <% end %>
    """
  end
end
