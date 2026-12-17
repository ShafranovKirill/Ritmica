defmodule RitmicaWeb.DetailPanel do
  @moduledoc """
  Summary and actions above URL-backed sections. The parent owns the route,
  permissions and dialog lifecycle. Each tab links to a LiveView patch.
  """
  use Phoenix.Component

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)
  attr(:current, :string, required: true)
  slot(:summary, required: true)
  slot(:actions)

  slot :tab do
    attr(:key, :string, required: true)
    attr(:patch, :string, required: true)
    attr(:count, :integer)
  end

  slot(:inner_block, required: true)

  def panel(assigns) do
    ~H"""
    <div class="detail-panel" id={@id}>
      <header :if={@summary != []} class="detail-summary">
        {render_slot(@summary)}
        <div :if={@actions != []} class="detail-actions">{render_slot(@actions)}</div>
      </header>
      <.tabs id={@id} label={@label} current={@current} tab={@tab} />
      <div class="detail-body">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)
  attr(:current, :string, required: true)
  attr(:class, :string, default: nil)
  attr(:tab, :list, required: true)

  def tabs(assigns) do
    ~H"""
      <nav :if={length(@tab) > 1 || !Enum.any?(@tab, &(&1.key == @current))} class={["detail-tabs", @class]} aria-label={@label}>
        <.link :for={tab <- @tab} id={"#{@id}-tab-#{tab.key}"} patch={tab.patch} replace
          aria-current={if tab.key == @current, do: "page"}>
          {if tab[:title], do: tab.title, else: render_slot(tab)}
          <span :if={tab[:count]} class="work-badge">{tab.count}</span>
        </.link>
      </nav>
    """
  end
end
