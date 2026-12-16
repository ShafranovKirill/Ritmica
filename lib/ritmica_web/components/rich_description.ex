defmodule RitmicaWeb.RichDescription do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:value, :string, default: nil)
  attr(:label, :string, required: true)
  attr(:hint, :string, default: nil)
  attr(:error, :string, default: nil)

  def editor(assigns) do
    ~H"""
    <div id={@id} phx-hook="StaffDescription" phx-update="ignore" class="staff-rich-editor"
      data-label={@label} data-toolbar={gettext("Форматирование текста")}
      data-hint-id={@hint && @id <> "-hint"} data-error-id={@error && @id <> "-error"}>
      <strong>{@label}</strong>
      <input type="hidden" name={@name} value={@value} />
      <div data-surface></div>
    </div>
    <p :if={@hint} id={@id <> "-hint"} class="work-hint">{@hint}</p>
    <RitmicaWeb.WorkplaceControls.field_error :if={@error} id={@id <> "-error"}>{@error}</RitmicaWeb.WorkplaceControls.field_error>
    """
  end
end
