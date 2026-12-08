defmodule RitmicaWeb.OrderGrip do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:label, :string, required: true)
  attr(:rest, :global)

  def grip(assigns) do
    ~H"""
    <SaladUI.Button.button type="button" variant="outline" class="order-grip"
      aria-label={@label} aria-keyshortcuts="Alt+ArrowUp Alt+ArrowDown"
      title={gettext("Потяните для перемещения или используйте Alt + ↑ / ↓")} {@rest}>
      <svg aria-hidden="true" focusable="false" width="16" height="20" viewBox="0 0 16 20" fill="currentColor">
    <circle cx="5" cy="4" r="1.5" /><circle cx="11" cy="4" r="1.5" />
    <circle cx="5" cy="10" r="1.5" /><circle cx="11" cy="10" r="1.5" />
    <circle cx="5" cy="16" r="1.5" /><circle cx="11" cy="16" r="1.5" />
      </svg>
    </SaladUI.Button.button>
    """
  end
end
