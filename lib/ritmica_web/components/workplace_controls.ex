defmodule RitmicaWeb.WorkplaceControls do
  use Gettext, backend: Ritmica.Gettext
  @moduledoc "Shared form controls for the administrative workplaces."
  use Phoenix.Component

  def more_icon(assigns) do
    ~H"""
    <svg width="16" height="16" aria-hidden="true">
      <use href="#ritmica-icon-ellipsis" />
    </svg>
    """
  end

  @variants %{
    "primary" => {"default", "work-primary"},
    "outline" => {"outline", "work-outline"},
    "danger" => {"destructive", "work-danger"},
    "icon" => {"outline", "work-outline"}
  }

  attr(:variant, :string, required: true, values: Map.keys(@variants))
  attr(:type, :string, default: nil)
  attr(:size, :string, default: "default")
  attr(:class, :any, default: nil)
  attr(:rest, :global, include: ~w(disabled form name value))
  slot(:inner_block, required: true)

  def button(assigns) do
    assigns = action_style(assigns)

    ~H"""
    <SaladUI.Button.button type={@type} size={if @variant == "icon", do: "icon", else: @size}
      variant={@salad} class={["work-button", @classes]} {@rest}>{render_slot(@inner_block)}</SaladUI.Button.button>
    """
  end

  attr(:variant, :string, default: "primary", values: ~w(primary outline danger))
  attr(:type, :string, default: nil, values: ["submit", nil])
  attr(:rest, :global, include: ~w(disabled form name value))
  slot(:inner_block, required: true)

  def save_button(assigns) do
    ~H"""
    <.button type={@type} variant={@variant} phx-disable-with={gettext("Сохраняем…")} {@rest}>
      {render_slot(@inner_block)}
    </.button>
    """
  end

  attr(:variant, :string, required: true, values: Map.keys(@variants))
  attr(:patch, :string, default: nil)
  attr(:navigate, :string, default: nil)
  attr(:href, :any, default: nil)
  attr(:replace, :boolean, default: false)
  attr(:class, :any, default: nil)
  attr(:rest, :global, include: ~w(download target rel))
  slot(:inner_block, required: true)

  def action_link(assigns) do
    assigns = action_style(assigns)

    ~H"""
    <.link patch={@patch} navigate={@navigate} href={@href} replace={@replace}
      class={["work-button", @classes]} {@rest}>{render_slot(@inner_block)}</.link>
    """
  end

  defp action_style(assigns) do
    if assigns.variant == "icon" && !assigns.rest[:"aria-label"] &&
         !assigns.rest[:"aria-labelledby"] do
      raise ArgumentError, "icon actions need aria-label or aria-labelledby"
    end

    {salad, base} = Map.fetch!(@variants, assigns.variant)
    assign(assigns, salad: salad, classes: [base, assigns.class])
  end

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)
  attr(:value, :string, required: true)
  attr(:type, :string, default: "text")
  attr(:copy_label, :string, default: nil)

  def copy_field(assigns) do
    ~H"""
    <.input id={@id} type={@type} readonly value={@value} aria-label={@label} />
    <.button type="button" variant="outline" data-copy-field={@id}>{@copy_label || gettext("Скопировать")}</.button>
    """
  end

  attr(:name, :string, required: true)
  attr(:value, :any, required: true)
  attr(:class, :string, default: nil)
  attr(:rest, :global, include: ~w(checked disabled required))
  slot(:before)
  slot(:inner_block)

  def radio(assigns) do
    ~H"""
    <SaladUI.Label.label class={@class}>
      {render_slot(@before)}
      <.input type="radio" name={@name} value={@value} {@rest} />
      {render_slot(@inner_block)}
    </SaladUI.Label.label>
    """
  end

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

  attr(:class, :any, default: nil)
  attr(:announce, :boolean, default: false)
  slot(:action)
  slot(:inner_block, required: true)

  def empty_state(assigns) do
    ~H"""
    <div class={["work-empty", "ritmica-empty", @class]}>
      <p role={if @announce, do: "status"}>{render_slot(@inner_block)}</p>
      {render_slot(@action)}
    </div>
    """
  end

  attr(:kind, :string, values: ~w(alert error status), default: "alert")
  attr(:rest, :global)
  slot(:inner_block, required: true)

  def alert(assigns) do
    ~H"""
    <p class={["work-alert", @kind == "error" && "work-alert-error"]} role={if @kind == "status", do: "status", else: "alert"} {@rest}>{render_slot(@inner_block)}</p>
    """
  end

  attr(:id, :string, required: true)
  attr(:title_id, :string, required: true)
  attr(:title, :string, required: true)
  attr(:transition, :boolean, default: false)

  def leave_dialog(assigns) do
    ~H"""
    <.dialog id={@id} class="work-card work-confirm" aria-labelledby={@title_id}>
      <h2 id={@title_id}>{@title}</h2>
      <div class="work-confirm-actions">
        <.button type="button" variant="primary" data-save>
          {if @transition, do: gettext("Сохранить и перейти"), else: gettext("Сохранить и выйти")}
        </.button>
        <.button type="button" variant="outline" data-discard>
          {if @transition, do: gettext("Перейти без сохранения"), else: gettext("Выйти без сохранения")}
        </.button>
        <.button type="button" variant="outline" data-stay>{gettext("Продолжить редактирование")}</.button>
      </div>
    </.dialog>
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
