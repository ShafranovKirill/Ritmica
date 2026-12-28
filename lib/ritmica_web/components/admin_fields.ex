defmodule RitmicaWeb.AdminFields do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  def undo_message(:forbidden), do: gettext("Нет доступа для отмены действия.")

  def undo_message(:undo_has_dependencies),
    do: gettext("У записи появились связанные данные. Отмена недоступна.")

  def undo_message(reason) when reason in [:undo_expired, :undo_unavailable],
    do: gettext("Время для отмены истекло или действие уже отменено.")

  def undo_message(_), do: gettext("Данные изменились. Отмена действия недоступна.")

  attr(:title, :string, required: true)
  attr(:sidebar, :boolean, default: true)
  attr(:heading_id, :string, default: nil)
  slot(:compact_actions)
  slot(:action)
  slot(:title_content)
  slot(:navigation)

  def page_header(assigns) do
    ~H"""
    <header class="admin-heading admin-page-heading">
      <div class="work-page-title">
        <RitmicaWeb.SidebarControls.rail_toggle :if={@sidebar}>
          <span :if={@compact_actions != []} class="header-compact-actions">
            {render_slot(@compact_actions)}
          </span>
        </RitmicaWeb.SidebarControls.rail_toggle>
        <h1 id={@heading_id} class={@title_content != [] && "work-sr-only"}>{@title}</h1>
        {render_slot(@title_content)}
        <span id="branch-panel-header"></span>
      </div>
      <div :if={@action != []} class="admin-actions">{render_slot(@action)}</div>
      {render_slot(@navigation)}
    </header>
    """
  end

  attr(:navigate, :string, default: nil)
  attr(:patch, :string, default: nil)
  attr(:replace, :boolean, default: false)
  attr(:label, :string, required: true)

  def back_link(assigns) do
    ~H"""
    <.link navigate={@navigate} patch={@patch} replace={@replace} class="work-inline-link work-back-link" aria-label={@label}>
      <span aria-hidden="true">←</span>
      <span class="work-back-full">{@label}</span>
      <span class="work-back-short" aria-hidden="true">{gettext("Назад")}</span>
    </.link>
    """
  end

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)
  attr(:class, :string, default: nil)
  slot(:inner_block, required: true)

  def header_tabs(assigns) do
    ~H"""
    <nav id={@id} class={["admin-tabs", "header-tabs", @class]} aria-label={@label} phx-hook="HeaderTabs">
      {render_slot(@inner_block)}
    </nav>
    """
  end

  attr(:id, :string, required: true)
  attr(:title, :string, required: true)
  attr(:trigger, :string, required: true)
  attr(:fallback_trigger, :string, default: nil)
  attr(:initial_focus, :string, default: nil)
  attr(:close_path, :string, required: true)
  attr(:size, :atom, values: [:default, :large, :wide], default: :default)
  attr(:modal_class, :string, default: nil)
  slot(:inner_block, required: true)

  def create_dialog(%{size: :wide} = assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.editor_dialog id={@id} title={@title} class={@modal_class}
      close_path={@close_path} phx-hook="GroupSheet" data-return-focus={@trigger}
      data-return-focus-fallback={@fallback_trigger} data-initial-focus={@initial_focus}>
      {render_slot(@inner_block)}
    </RitmicaWeb.WorkplaceControls.editor_dialog>
    """
  end

  def create_dialog(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog id={@id} phx-hook="GroupSheet" class={["work-card work-confirm studio-create-dialog", @size == :large && "studio-create-dialog-large", @modal_class]}
      aria-labelledby={@id <> "-title"} data-return-focus={@trigger} data-return-focus-fallback={@fallback_trigger}
      data-initial-focus={@initial_focus}>
      <header class="studio-create-dialog-header">
        <h2 id={@id <> "-title"}>{@title}</h2>
        <.link patch={@close_path} replace data-group-close aria-label={gettext("Закрыть")} class="ritmica-dialog-close"></.link>
      </header>
      <div :if={@size == :large} class="studio-create-dialog-body">{render_slot(@inner_block)}</div>
      {if @size != :large, do: render_slot(@inner_block)}
    </RitmicaWeb.WorkplaceControls.dialog>
    """
  end

  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:value, :any, default: nil)
  attr(:type, :string, default: "text")
  attr(:options, :list, default: [])
  attr(:staff, :list, default: [])
  attr(:error, :string, default: nil)
  attr(:hint_id, :string, default: nil)

  attr(:rest, :global,
    include:
      ~w(min max step maxlength autocomplete form inputmode pattern placeholder list required accept readonly)
  )

  def field(%{type: "tel"} = assigns) do
    international = Regex.match?(~r/\A\+[1-689][0-9]{7,14}\z/, assigns.value || "")

    rest =
      Map.merge(assigns.rest, %{
        maxlength: if(international, do: 16, else: 12),
        inputmode: "numeric"
      })

    render_field(assign(assigns, :rest, rest))
  end

  def field(assigns), do: render_field(assigns)

  defp render_field(assigns) do
    assigns =
      assign(
        assigns,
        :error_id,
        assigns.error &&
          (assigns.rest[:id] || Phoenix.HTML.Form.input_id(nil, assigns.name)) <> "-error"
      )

    assigns =
      assign(
        assigns,
        :described_by,
        Enum.join(Enum.reject([assigns.hint_id, assigns.error_id], &is_nil/1), " ")
      )

    ~H"""
    <RitmicaWeb.SelectField.select :if={@type == "select"} id={@rest[:id] || "field-" <> String.replace(@name, ~r/[^a-zA-Z0-9_-]+/, "-")} name={@name}
      label={@label} value={@value} options={@options} staff={@staff} required={!!@rest[:required]} error={@error} hint_id={@hint_id} />
    <SaladUI.Label.label :if={@type != "select"} class="work-field">
      <span>{@label}</span>
      <SaladUI.Textarea.textarea :if={@type == "textarea"} name={@name} value={@value} aria-label={@error && @label} aria-invalid={@error && "true"} aria-describedby={@described_by != "" && @described_by} {@rest} />
      <.search_input :if={@type == "search"} name={@name} value={@value}
        aria-invalid={@error && "true"} aria-describedby={@described_by != "" && @described_by} {@rest} />
      <RitmicaWeb.WorkplaceControls.input :if={@type not in ["textarea", "select", "search"]} type={@type} name={@name} value={@value} aria-label={@error && @label} aria-invalid={@error && "true"} aria-describedby={@described_by != "" && @described_by} {@rest} />
    </SaladUI.Label.label>
    <RitmicaWeb.WorkplaceControls.field_error :if={@type != "select" && @error} id={@error_id}>{@error}</RitmicaWeb.WorkplaceControls.field_error>
    """
  end

  attr(:name, :string, default: nil)
  attr(:value, :string, default: nil)

  attr(:rest, :global,
    include: ~w(autocomplete form maxlength placeholder required readonly autofocus)
  )

  def search_input(assigns) do
    rest =
      assigns.rest
      |> Map.put_new(:placeholder, gettext("Поиск"))
      |> Map.put_new(:autocomplete, "off")
      |> Map.put_new(:"phx-debounce", "300")

    assigns = assign(assigns, :rest, rest)

    ~H"""
    <span class="ritmica-search">
      <RitmicaWeb.WorkplaceControls.input type="search" name={@name} value={@value} {@rest} />
      <svg class="ritmica-search-icon" aria-hidden="true" width="18" height="18" viewBox="0 0 24 24"
        fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round">
        <circle cx="10.5" cy="10.5" r="7.5" />
        <path d="M16 16l5 5" />
      </svg>
    </span>
    """
  end

  attr(:start_name, :string, required: true)
  attr(:end_name, :string, required: true)
  attr(:start_value, :any, required: true)
  attr(:end_value, :any, required: true)
  attr(:start_label, :string, required: true)
  attr(:end_label, :string, required: true)
  attr(:type, :string, default: "date")

  def interval(assigns) do
    ~H"""
    <div class="branch-contact-grid">
      <.field name={@start_name} type={@type} label={@start_label} value={@start_value} required />
      <.field name={@end_name} type={@type} label={@end_label} value={@end_value} required />
    </div>
    """
  end

  attr(:label, :string, required: true)
  attr(:danger, :boolean, default: false)
  slot(:inner_block)

  def save_bar(assigns) do
    ~H"""
    <footer class="form-save-bar">
      {render_slot(@inner_block)}
      <SaladUI.Button.button type="submit" variant={if @danger, do: "destructive", else: "default"}
        class={["work-button", if(@danger, do: "work-danger", else: "work-primary")]} phx-disable-with={gettext("Сохраняем…")}>{@label}</SaladUI.Button.button>
    </footer>
    """
  end

  attr(:sections, :list, required: true)

  def section_nav(assigns) do
    ~H"""
    <nav id={elem(hd(@sections), 0) <> "-navigation"} phx-hook="SectionNavigation" class="work-section-nav" aria-label={gettext("Разделы формы")}>
      <SaladUI.Button.button :for={{id, label, error} <- @sections} type="button" variant="outline"
        class="work-button work-outline" aria-controls={id} phx-click={Phoenix.LiveView.JS.focus(to: "#" <> id)}>
        {label}<span :if={error}>{gettext(" · Проверьте поля")}</span>
      </SaladUI.Button.button>
    </nav>
    """
  end

  attr(:id, :string, required: true)
  attr(:value, :string, default: nil)
  attr(:sample, :string, default: nil)
  attr(:error, :string, default: nil)

  attr(:name, :string, default: "schedule_color")
  attr(:label, :string, default: nil)

  def schedule_palette(assigns) do
    colors = [
      {gettext("По умолчанию"), ""},
      {gettext("Синий"), "#5177a4"},
      {gettext("Зелёный"), "#498269"},
      {gettext("Охра"), "#aa7942"},
      {gettext("Сиреневый"), "#896fa3"}
    ]

    custom =
      assigns.value not in [nil, ""] && Enum.all?(colors, fn {_, hex} -> hex != assigns.value end)

    colors = if custom, do: colors ++ [{assigns.value, assigns.value}], else: colors

    assigns =
      assign(assigns,
        colors: colors,
        color: if(Regex.match?(~r/\A#[a-fA-F0-9]{6}\z/, assigns.value || ""), do: assigns.value)
      )

    ~H"""
    <div class="staff-editor-fields">
      <.field name={@name} type="select" id={@id} label={@label || gettext("Цвет в журнале")} value={@value || ""} options={@colors} error={@error} />
      <div class="schedule-color-sample" style={@color && "--sample-color: #{@color}"}>
        <small>{gettext("Образец записи в журнале")}</small><strong>{@sample}</strong>
      </div>
    </div>
    """
  end

  defdelegate initials(name), to: RitmicaWeb.Values

  attr(:id, :string, required: true)
  attr(:method, :string, required: true)
  attr(:error, :string, default: nil)

  def new_login_fields(assigns) do
    ~H"""
    <.field id={@id <> "-method"} name="access_method" type="select" label={gettext("Способ входа")}
      value={@method} options={[{gettext("Отправить ссылку на почту"), "invite"}, {gettext("Задать пароль"), "password"}]} />
    <.field :if={@method == "password"} id={@id <> "-password"} name="password" type="password"
      label={gettext("Начальный пароль (минимум 12 символов)")} autocomplete="new-password"
      maxlength="512" required error={@error} />
    """
  end

  defdelegate booking_price(minor, currency), to: RitmicaWeb.Values
  defdelegate amount_minor(value), to: RitmicaWeb.Values

  def id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> id
      _ -> nil
    end
  end

  def id(_), do: nil

  def options(items), do: Enum.map(items, &{&1.name, &1.id})
  attr(:values, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:branch, :map, default: nil)
  attr(:include_map, :boolean, default: true)

  def booking_links(assigns) do
    ~H"""
    <div class="admin-stack">
      <h3>{gettext("Ссылки для онлайн-записи")}</h3>
      <p class="work-hint">{gettext("В шапке страницы появятся иконки только для заполненных ссылок.")}</p>
      <div class="branch-contact-grid">
        <.field :for={{field, label, example} <- [
          {:instagram_url, "Instagram", "https://www.instagram.com/studio/"},
          {:vk_url, gettext("ВКонтакте"), "https://vk.com/studio"},
          {:telegram_url, "Telegram", "https://t.me/studio"}
        ]} name={to_string(field)} type="url" label={label} placeholder={example} maxlength="2048"
          value={Map.get(@values, to_string(field), @branch && Map.get(@branch, field))}
          error={@errors[to_string(field)]} />
        <.booking_map_link :if={@include_map} values={@values} errors={@errors} branch={@branch} />
      </div>
    </div>
    """
  end

  attr(:values, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:branch, :map, default: nil)

  def booking_map_link(assigns) do
    ~H"""
    <div>
      <% hint = "booking-yandex-hint-#{@branch && @branch.id || "new"}" %>
      <.field name="yandex_url" type="url" label={gettext("Ссылка на Яндекс Карты")}
        placeholder="https://yandex.ru/maps/org/…" maxlength="2048" hint_id={hint}
        value={Map.get(@values, "yandex_url", @branch && Map.get(@branch, :yandex_url))}
        error={@errors["yandex_url"]} />
      <p class="work-hint" id={hint}>{gettext("Эта необязательная ссылка добавляет отдельную кнопку Яндекс Карт в блок адреса.")}</p>
    </div>
    """
  end

  def zones, do: Tzdata.zone_list() |> Enum.sort()

  def errors({:error, {:space, index, changeset}}),
    do: %{"spaces" => {index, errors({:error, changeset})}}

  def errors({:error, %Ecto.Changeset{errors: errors}}) do
    dates = Enum.flat_map(errors, fn {_, {_, opts}} -> opts[:dates] || [] end)
    initial = if dates == [], do: %{}, else: %{"conflict_dates" => dates}

    for {field, {message, _}} <- Enum.reverse(errors), into: initial do
      {to_string(field),
       if(field == :path,
         do: message,
         else: validation_message(message)
       )}
    end
  end

  def errors({:error, {:space_conflict, _, message, dates}}),
    do: %{"space_ids" => message, "conflict_dates" => dates}

  def errors({:error, {:invalid_field, field}}),
    do: %{to_string(field) => gettext("Проверьте это поле.")}

  def errors({:error, :invalid_email}),
    do: %{"owner_email" => gettext("Введите адрес в формате name@example.com.")}

  def errors(_), do: %{}

  defp validation_message("Конфликт расписания" <> _ = message), do: message

  defp validation_message("prepayment requires online payment"),
    do: gettext("Для обязательной предоплаты выберите «Онлайн» или выключите предоплату.")

  defp validation_message("choose at least one service"),
    do: gettext("Выберите хотя бы одну услугу.")

  defp validation_message("space was changed. Reopen the branch"),
    do: gettext("Пространство изменилось. Откройте локацию заново.")

  defp validation_message("custom opening hours do not fit for %{space}"),
    do: gettext("Скорректируйте график пространств в пределах часов локации.")

  defp validation_message("can't be blank"), do: gettext("Заполните поле.")
  defp validation_message("has already been taken"), do: gettext("Значение уже используется.")

  defp validation_message("invalid social link"),
    do: gettext("Укажите HTTPS-ссылку на страницу в этом сервисе.")

  defp validation_message("must be an IANA time zone"), do: gettext("Выберите часовой пояс IANA.")

  defp validation_message("provide a phone number or email"),
    do: gettext("Укажите телефон или почту.")

  defp validation_message("provide day or weekday"), do: gettext("Укажите дату или день недели.")

  defp validation_message("invalid opening hours"),
    do: gettext("Укажите для рабочего дня время закрытия позже открытия.")

  defp validation_message("provide only one"),
    do: gettext("Укажите только дату или только день недели.")

  defp validation_message("document storage unavailable"),
    do: gettext("Хранилище документов недоступно.")

  defp validation_message(_), do: gettext("Проверьте формат и допустимое значение.")
end
