defmodule RitmicaWeb.SidebarControls do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  @brand_path Path.expand("../../../priv/static/brand/ritmica-graphite.svg", __DIR__)
  @wordmark_path Path.expand("../../../priv/static/brand/ritmica-graphite-wordmark.svg", __DIR__)
  @external_resource @brand_path
  @external_resource @wordmark_path
  @brand_source "data:image/svg+xml;base64," <> Base.encode64(File.read!(@brand_path))
  @wordmark_source "data:image/svg+xml;base64," <> Base.encode64(File.read!(@wordmark_path))

  def brand_source(:mark), do: @brand_source
  def brand_source(:wordmark), do: @wordmark_source

  slot(:inner_block)

  def rail_toggle(assigns) do
    ~H"""
    <ritmica-rail-toggle>
      <SaladUI.Button.button type="button" variant="outline" class="work-menu-toggle"
        data-journal-rail aria-controls="work-sidebar-nav" aria-expanded="true"
        aria-label={gettext("Свернуть или развернуть меню")} data-tooltip={gettext("Боковое меню")}>
        <.icon name="panel-left" />
      </SaladUI.Button.button>
      {render_slot(@inner_block)}
    </ritmica-rail-toggle>
    """
  end

  attr(:name, :string, required: true)

  def icon(assigns) do
    ~H"""
    <svg class="work-nav-icon" width="18" height="18" fill="none" stroke="currentColor"
      stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <use href={"#ritmica-icon-" <> @name} />
    </svg>
    """
  end
end
