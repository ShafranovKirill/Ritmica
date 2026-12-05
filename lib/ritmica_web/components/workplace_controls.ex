defmodule RitmicaWeb.WorkplaceControls do
  use Gettext, backend: Ritmica.Gettext
  @moduledoc "Shared form controls for the administrative workplaces."
  use Phoenix.Component

  attr(:class, :string, default: "work-loading")
  attr(:label, :string, default: nil)

  def loading(assigns) do
    ~H"""
    <div class={["work-loading-region", @class]} role="status">
      <span class="work-sr-only">{@label || gettext("Загрузка данных")}</span>
      <span class="work-spinner" aria-hidden="true"></span>
    </div>
    """
  end

  attr(:id, :string, default: nil)
  slot(:inner_block, required: true)

  def field_error(assigns) do
    ~H"""
    <SaladUI.Form.form_message id={@id} class="ritmica-field-error" role="alert">{render_slot(@inner_block)}</SaladUI.Form.form_message>
    """
  end

  def validation_template(assigns) do
    ~H"""
    <template id="ritmica-field-error-template"><.field_error> </.field_error></template>
    <script defer src="/work-assets/workplace/field-validation.js"></script>
    """
  end

  attr(:type, :string, required: true)

  attr(:rest, :global,
    include: ~w(name value checked required min max step disabled placeholder autocomplete)
  )

  def input(assigns) do
    ~H"""
    <SaladUI.Input.input type={@type} class={if @type in ["radio", "checkbox"], do: "w-4 h-4 p-0 shrink-0"} {@rest} />
    """
  end

  attr(:name, :string, required: true)
  attr(:value, :any, default: "on")
  attr(:checked, :boolean, default: false)
  attr(:rest, :global, include: ~w(disabled required))

  def checkbox(assigns) do
    ~H"""
    <SaladUI.Checkbox.checkbox :if={@value == "true" and !@rest[:disabled]} name={@name} value={@checked} {@rest} />
    <%!-- Collection checkboxes submit their item ID and omit unchecked items. --%>
    <.input :if={@value != "true" or @rest[:disabled]} type="checkbox" name={@name} value={@value} checked={@checked} {@rest} />
    """
  end

  attr(:value, :any, default: nil)

  attr(:rest, :global,
    include: ~w(name rows cols maxlength minlength readonly disabled required placeholder)
  )

  def textarea(assigns) do
    ~H"""
    <SaladUI.Textarea.textarea value={@value} {@rest} />
    """
  end

  attr(:name, :string, required: true)
  attr(:rest, :global)

  def otp(assigns) do
    ~H"""
    <span class="work-otp">
      <SaladUI.Input.input name={@name} type="text" autocomplete="one-time-code" maxlength="6" pattern="[0-9]{6}" required {%{inputmode: "numeric"}} {@rest} />
    </span>
    """
  end

  attr(:class, :any, default: nil)
  attr(:rest, :global, include: ~w(name required disabled multiple size form autocomplete))
  slot(:inner_block, required: true)

  def native_select(assigns) do
    ~H"""
    <select class={TwMerge.merge(["rounded-md border border-input bg-background text-sm", @class])} {@rest}>{render_slot(@inner_block)}</select>
    """
  end

  # Keep the HTMLDialogElement expected by the modal focus and cancellation hooks.
  attr(:class, :any, default: nil)
  attr(:rest, :global, include: ~w(open))
  slot(:inner_block, required: true)

  def dialog(assigns) do
    ~H"""
    <dialog class={TwMerge.merge(["rounded-md border border-input bg-background text-foreground shadow-lg", @class])} {@rest}>{render_slot(@inner_block)}</dialog>
    """
  end
end
