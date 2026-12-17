defmodule RitmicaWeb.DataTable do
  @moduledoc false
  use Phoenix.Component

  attr(:class, :string, default: "")
  attr(:rest, :global)
  slot(:inner_block, required: true)

  def table(assigns) do
    ~H"""
    <div class="data-table-scroll" tabindex="0">
      <SaladUI.Table.table class={"data-table " <> @class} {@rest}>
        {render_slot(@inner_block)}
      </SaladUI.Table.table>
    </div>
    """
  end

  attr(:label, :string, required: true)
  attr(:icon, :string, required: true)
  attr(:patch, :string, default: nil)
  attr(:navigate, :string, default: nil)
  attr(:rest, :global)

  def action(assigns) do
    ~H"""
    <.link patch={@patch} navigate={@navigate} title={@label} class="work-button work-outline table-action" {@rest}>
      <svg width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.7"
        stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <use href={"/work-assets/vendor/lucide.svg#" <> @icon} />
      </svg>
      <span class="work-sr-only">{@label}</span>
    </.link>
    """
  end
end
