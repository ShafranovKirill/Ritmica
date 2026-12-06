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
end
