defmodule RitmicaWeb.WorkplaceControls do
  use Gettext, backend: Ritmica.Gettext
  @moduledoc "Shared form controls for the administrative workplaces."
  use Phoenix.Component

  attr(:id, :string, default: nil)
  slot(:inner_block, required: true)

  def field_error(assigns) do
    ~H"""
    <SaladUI.Form.form_message id={@id} class="ritmica-field-error" role="alert">{render_slot(@inner_block)}</SaladUI.Form.form_message>
    """
  end

  attr(:id, :string, default: nil)
  attr(:class, :string, default: nil)
  attr(:close_event, :string, default: nil)
  attr(:close_token, :any, default: nil)
  attr(:kind, :string, default: "info", values: ~w(info success error))
  attr(:rest, :global)
  slot(:action)
  slot(:inner_block, required: true)

  def toast(assigns) do
    ~H"""
    <ritmica-toast id={@id} class={["ritmica-toast", @class]} popover="manual" role={if @kind == "error", do: "alert", else: "status"} data-kind={@kind} {@rest}>
      <span class="ritmica-toast-icon" aria-hidden="true">{case @kind do
        "success" -> "✓"
        "error" -> "!"
        _ -> "i"
      end}</span>
      <span data-toast-message>{render_slot(@inner_block)}</span>
      {render_slot(@action)}
      <SaladUI.Button.button type="button" variant="outline" aria-label={gettext("Скрыть сообщение")}
        class="ritmica-toast-close" data-toast-close phx-click={@close_event} phx-value-token={@close_token}>×</SaladUI.Button.button>
    </ritmica-toast>
    """
  end

  def toast_assets(assigns) do
    ~H"""
    <link rel="stylesheet" href="/work-assets/workplace/toast.css" />
    <script type="module" src="/work-assets/workplace/toast.js"></script>
    """
  end

  def validation_template(assigns) do
    ~H"""
    <template id="ritmica-field-error-template"><.field_error> </.field_error></template>
    <script defer src="/work-assets/workplace/field-validation.js"></script>
    """
  end

  def focus_assets(assigns) do
    ~H"""
    <link rel="stylesheet" href="/work-assets/workplace/focus-visibility.css" />
    <script defer src="/work-assets/workplace/focus-visibility.js"></script>
    """
  end

  attr(:type, :string, default: "text")
  attr(:class, :any, default: nil)

  attr(:rest, :global,
    include:
      ~w(name value checked required min max step disabled placeholder autocomplete
                accept form list maxlength minlength pattern readonly inputmode autofocus multiple)
  )

  def input(assigns) do
    ~H"""
    <input type={@type} class={[
      @type in ~w(checkbox radio) && "w-4 h-4 p-0 shrink-0",
      @type not in ~w(checkbox radio range hidden) && "work-input",
      @class
    ]} {@rest} />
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
      <.input name={@name} type="text" autocomplete="one-time-code" maxlength="6" pattern="[0-9]{6}" required {%{inputmode: "numeric"}} {@rest} />
    </span>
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

  attr(:id, :string, required: true)
  attr(:title, :string, required: true)
  attr(:class, :string, required: true)
  attr(:close_path, :string, default: nil)
  attr(:close_event, :string, default: nil)
  attr(:close_label, :string, default: nil)
  attr(:drawer, :boolean, default: false)
  attr(:close_visit, :boolean, default: false)
  attr(:group_close, :boolean, default: true)
  attr(:rest, :global)
  slot(:inner_block, required: true)

  def editor_dialog(assigns) do
    ~H"""
    <.dialog id={@id} class={["work-sheet", !@drawer && "wide-editor", @class]}
      aria-labelledby={@id <> "-title"} {@rest}>
      <h2 id={@id <> "-title"} class="work-sr-only">{@title}</h2>
      <SaladUI.Button.button :if={@close_event} type="button" phx-click={@close_event}
        data-group-close={@group_close || nil} class="ritmica-dialog-close"
        aria-label={@close_label || gettext("Закрыть")}>
        <span class="work-sr-only">{@close_label || gettext("Закрыть")}</span>
      </SaladUI.Button.button>
      <.link :if={!@close_event} patch={@close_path} replace data-group-close={@group_close || nil} data-close-visit={@close_visit || nil}
        class="ritmica-dialog-close" aria-label={@close_label || gettext("Закрыть")}></.link>
      <div class={if !@drawer, do: "wide-editor-body"}>{render_slot(@inner_block)}</div>
    </.dialog>
    """
  end
end
