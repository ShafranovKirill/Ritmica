defmodule RitmicaWeb.Settings do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:title, :string, required: true)
  attr(:description, :string, required: true)
  slot(:inner_block, required: true)

  def section(assigns) do
    ~H"""
    <section class="settings-section" aria-label={@title}>
      <header>
        <h3>{@title}</h3>
        <p>{@description}</p>
      </header>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr(:hint_id, :string)
  attr(:id, :string, required: true)
  attr(:label, :string, required: true)
  attr(:description, :string, required: true)
  slot(:inner_block, required: true)

  def row(assigns) do
    assigns = assign_new(assigns, :hint_id, fn -> assigns.id <> "-hint" end)

    ~H"""
    <div id={@id} class="settings-row">
      <div>
        <strong>{@label}</strong>
        <p id={@hint_id}>{@description}</p>
      </div>
      <div class="settings-control">
        <div>{render_slot(@inner_block, @hint_id)}</div>
        <span id={@id <> "-status"} role="status" phx-update="ignore"
          data-saving={gettext("Сохраняем…")} data-saved={gettext("Сохранено")}
          data-failed={gettext("Не удалось сохранить. Нажмите Enter, чтобы повторить.")}></span>
      </div>
    </div>
    """
  end

  attr(:hint_id, :string, default: nil)
  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:description, :string, required: true)
  attr(:type, :string, default: "text")
  attr(:value, :any, required: true)
  attr(:unit, :string, default: nil)
  attr(:error, :string, default: nil)
  attr(:options, :list, default: [])

  attr(:rest, :global,
    include:
      ~w(required maxlength min max step placeholder inputmode readonly pattern autocomplete)
  )

  def field(assigns) do
    ~H"""
    <.row :let={hint} id={@id <> "-row"} hint_id={@hint_id || @id <> "-hint"} label={@label} description={@description}>
      <RitmicaWeb.AdminFields.field hide_label id={@id} hint_id={hint} name={@name}
        label={@label} type={@type} value={@value} options={@options} unit={@unit} error={@error} {@rest} />
    </.row>
    """
  end

  attr(:name, :string, required: true)
  attr(:checked, :boolean, required: true)
  attr(:label, :string, required: true)
  attr(:hint, :string, default: nil)
  attr(:hint_id, :string, default: nil)

  def switch(assigns) do
    ~H"""
    <SaladUI.Label.label class="service-toggle settings-switch settings-row">
      <span><strong>{@label}</strong><small :if={@hint} id={@hint_id}>{@hint}</small></span>
      <RitmicaWeb.WorkplaceControls.checkbox name={@name} role="switch" value="true"
        aria-label={@label} aria-describedby={@hint_id} checked={@checked} />
    </SaladUI.Label.label>
    """
  end
end
