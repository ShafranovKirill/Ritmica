defmodule RitmicaWeb.SharedItem do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:masculine, :boolean, default: false)

  def badge(assigns) do
    ~H"""
    <SaladUI.Badge.badge variant="secondary" class="work-badge">{if @masculine, do: gettext("Общий"), else: gettext("Общая")}</SaladUI.Badge.badge>
    """
  end

  attr(:masculine, :boolean, default: false)
  attr(:name, :string, default: "shared")
  attr(:checked, :boolean, required: true)
  attr(:existing, :boolean, required: true)

  def scope(assigns) do
    ~H"""
    <div class="admin-stack">
      <SaladUI.Label.label class="service-toggle">
        <RitmicaWeb.WorkplaceControls.checkbox name={@name} value="true" checked={@checked} />
        {if @masculine, do: gettext("Общий для всех филиалов"), else: gettext("Общая для всех филиалов")}
      </SaladUI.Label.label>
      <span :if={@existing && @checked} class="work-hint">{gettext("Изменения действуют во всей организации. Отключения в филиалах сохранятся.")}</span>
    </div>
    """
  end

  attr(:item, :map, required: true)
  attr(:kind, :string, values: ["type", "promotion"], required: true)

  def loyalty_status(assigns) do
    promotion = assigns.kind == "promotion"
    active = !promotion || assigns.item.active
    enabled = active && assigns.item.branch_visible
    local = !is_nil(assigns.item.owner_branch_id)

    status =
      cond do
        promotion && enabled -> gettext("Включена")
        promotion && !active && !local -> gettext("Выключена для всех")
        promotion -> gettext("Выключена")
        enabled -> gettext("Включён")
        true -> gettext("Выключен")
      end

    assigns = assign(assigns, status: status)

    ~H"""
    <SaladUI.Badge.badge variant="secondary" class="work-badge">{@status}</SaladUI.Badge.badge>
    """
  end

  attr(:name, :string, required: true)
  attr(:checked, :boolean, required: true)
  attr(:label, :string, required: true)
  attr(:hint, :string, default: nil)

  def setting(assigns) do
    ~H"""
    <SaladUI.Label.label class="service-toggle loyalty-setting">
      <span>{@label}<small :if={@hint}>{@hint}</small></span>
      <RitmicaWeb.WorkplaceControls.checkbox name={@name} role="switch" value="true" checked={@checked} />
    </SaladUI.Label.label>
    """
  end

  attr(:kind, :string, required: true)
  attr(:item, :map, required: true)
  attr(:event, :string, default: "branch-visibility")

  def visibility(assigns) do
    label =
      if assigns.item.branch_visible,
        do: gettext("Отключить в этом филиале"),
        else: gettext("Включить в этом филиале")

    assigns = assign(assigns, :label, label)

    ~H"""
    <span :if={!@item.branch_visible} class="work-hint">{gettext("Отключено здесь")}</span>
    <SaladUI.Button.button variant="outline" class="work-button work-outline table-action" type="button" title={@label}
      id={"visibility-#{@kind}-#{@item.id}"} phx-click={@event} phx-value-id={@item.id}
      phx-value-visible={to_string(!@item.branch_visible)}>
      <svg width="17" height="17" viewBox="0 0 24 24" stroke="currentColor" fill="none"
        stroke-width="1.8" stroke-linecap="round" aria-hidden="true">
        <path d="M2 12Q12 -4 22 12Q12 28 2 12Z" />
        <circle cx="12" cy="12" r="3" />
        <path :if={@item.branch_visible} d="M3 3L21 21" />
      </svg>
      <span class="work-sr-only">{@label}</span>
    </SaladUI.Button.button>
    """
  end
end
