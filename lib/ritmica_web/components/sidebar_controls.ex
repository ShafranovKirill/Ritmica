defmodule RitmicaWeb.SidebarControls do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  def rail_toggle(assigns) do
    ~H"""
    <ritmica-rail-toggle>
      <SaladUI.Button.button type="button" variant="outline" class="work-menu-toggle"
        data-journal-rail aria-controls="work-sidebar-nav" aria-expanded="true"
        aria-label={gettext("Свернуть или развернуть меню")} data-tooltip={gettext("Боковое меню")}>
        <.icon name="panel-left" />
      </SaladUI.Button.button>
    </ritmica-rail-toggle>
    """
  end

  attr(:name, :string, required: true)

  def icon(assigns) do
    ~H"""
    <svg class="work-nav-icon" width="18" height="18" fill="none" stroke="currentColor"
      stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <use href={"/work-assets/vendor/lucide.svg#" <> @name} />
    </svg>
    """
  end
end
