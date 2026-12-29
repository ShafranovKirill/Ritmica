defmodule RitmicaWeb.DataTable do
  @moduledoc false
  use Phoenix.Component

  attr(:class, :string, default: "")
  attr(:loading, :boolean, default: false)
  attr(:loading_label, :string, default: nil)
  attr(:rest, :global)
  attr(:rows, :list, default: [])
  attr(:row_id, :any, default: nil)
  slot(:inner_block)
  slot(:empty)

  slot :col do
    attr(:label, :string, required: true)
    attr(:class, :string)
    attr(:align, :string, values: ~w(center end))
    attr(:row_header, :boolean)
    attr(:label_visibility, :atom, values: [:header, :sr_only])
  end

  def table(assigns) do
    ~H"""
    <RitmicaWeb.Loading.region class="data-table-scroll" tabindex="0" type={:table} loading={@loading} label={@loading_label}>
      <SaladUI.Table.table class={"data-table " <> @class} {@rest}>
        <%= if @col == [] do %>
          {render_slot(@inner_block)}
        <% else %>
          <SaladUI.Table.table_header>
            <SaladUI.Table.table_row>
              <SaladUI.Table.table_head :for={col <- @col} class={col[:class]} data-align={col[:align]} {%{scope: "col"}}>
                <%= if col[:label_visibility] == :sr_only do %>
                  <span class="work-sr-only">{col.label}</span>
                <% else %>
                  {col.label}
                <% end %>
              </SaladUI.Table.table_head>
            </SaladUI.Table.table_row>
          </SaladUI.Table.table_header>
          <SaladUI.Table.table_body>
            <SaladUI.Table.table_row :for={row <- @rows} id={@row_id && @row_id.(row)}>
              <%= for col <- @col do %>
                <%= if col[:row_header] do %>
                  <SaladUI.Table.table_head class={col[:class]} data-align={col[:align]} {%{scope: "row"}}>
                    {render_slot(col, row)}
                  </SaladUI.Table.table_head>
                <% else %>
                  <SaladUI.Table.table_cell class={col[:class]} data-align={col[:align]} data-label={unless col[:label_visibility], do: col.label}>
                    {render_slot(col, row)}
                  </SaladUI.Table.table_cell>
                <% end %>
              <% end %>
            </SaladUI.Table.table_row>
            <SaladUI.Table.table_row :if={@rows == [] && @empty != [] && !@loading}>
              <SaladUI.Table.table_cell {%{colspan: length(@col)}}>{render_slot(@empty)}</SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
          </SaladUI.Table.table_body>
        <% end %>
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
