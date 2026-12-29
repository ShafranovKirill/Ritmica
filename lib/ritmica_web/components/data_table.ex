defmodule RitmicaWeb.DataTable do
  @moduledoc false
  use Phoenix.Component

  attr(:class, :string, default: "")
  attr(:loading, :boolean, default: false)
  attr(:loading_label, :string, default: nil)
  attr(:rest, :global)
  slot(:inner_block, required: true)

  def table(assigns) do
    ~H"""
    <RitmicaWeb.Loading.region class="data-table-scroll" tabindex="0" type={:table} loading={@loading} label={@loading_label}>
      <SaladUI.Table.table class={"data-table " <> @class} {@rest}>
        {render_slot(@inner_block)}
      </SaladUI.Table.table>
    </RitmicaWeb.Loading.region>
    """
  end

  attr(:label, :string, required: true)
  attr(:icon, :string, required: true)
  attr(:patch, :string, default: nil)
  attr(:navigate, :string, default: nil)
  attr(:rest, :global)

  def action(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.action_link patch={@patch} navigate={@navigate} title={@label} variant="outline" class="table-action" {@rest}>
      <svg width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.7"
        stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <use href={"#ritmica-icon-" <> @icon} />
      </svg>
      <span class="work-sr-only">{@label}</span>
    </RitmicaWeb.WorkplaceControls.action_link>
    """
  end
end
