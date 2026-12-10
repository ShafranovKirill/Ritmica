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
  slot(:action)

  def page_header(assigns) do
    ~H"""
    <header class="admin-heading admin-page-heading">
      <div class="work-page-title">
        <RitmicaWeb.WorkplaceSidebar.rail_toggle :if={@sidebar} />
        <h1 id={@heading_id}>{@title}</h1>
        <span id="branch-panel-header"></span>
      </div>
      <div :if={@action != []} class="admin-actions">{render_slot(@action)}</div>
    </header>
    """
  end

  attr(:id, :string, required: true)
  attr(:title, :string, required: true)
  attr(:trigger, :string, required: true)
  attr(:close_path, :string, required: true)
  slot(:inner_block, required: true)

  def create_dialog(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog id={@id} phx-hook="GroupSheet" class="work-card work-confirm studio-create-dialog"
      aria-labelledby={@id <> "-title"} data-return-focus={@trigger}>
      <header class="studio-create-dialog-header">
        <h2 id={@id <> "-title"}>{@title}</h2>
        <.link patch={@close_path} replace data-group-close aria-label={gettext("Закрыть")} class="ritmica-dialog-close"></.link>
      </header>
      {render_slot(@inner_block)}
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
      ~w(min max step maxlength autocomplete inputmode pattern placeholder list required accept readonly)
  )

  def field(assigns) do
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
      <SaladUI.Input.input :if={@type not in ["textarea", "select"]} type={@type} name={@name} value={@value} aria-label={@error && @label} aria-invalid={@error && "true"} aria-describedby={@described_by != "" && @described_by} {@rest} />
    </SaladUI.Label.label>
    <RitmicaWeb.WorkplaceControls.field_error :if={@type != "select" && @error} id={@error_id}>{@error}</RitmicaWeb.WorkplaceControls.field_error>
    """
  end

  def initials(name) do
    name
    |> String.split()
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
  end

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

  def booking_price(minor, currency) do
    rubles =
      minor
      |> div(100)
      |> Integer.to_string()
      |> String.replace(~r/\B(?=(\d{3})+(?!\d))/, " ")

    cents = rem(minor, 100)
    fraction = if cents == 0, do: "", else: "," <> String.pad_leading(to_string(cents), 2, "0")
    unit = if currency == "RUB", do: "₽", else: currency
    rubles <> fraction <> " " <> unit
  end

  def amount_minor(value) when is_binary(value) and byte_size(value) <= 14 do
    case Regex.run(~r/\A(\d{1,10})(?:[.,](\d{1,2}))?\z/, String.trim(value)) do
      [_, whole, cents] ->
        String.to_integer(whole) * 100 + String.to_integer(String.pad_trailing(cents, 2, "0"))

      [_, whole] ->
        String.to_integer(whole) * 100

      _ ->
        nil
    end
  end

  def amount_minor(_), do: nil

  def id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> id
      _ -> nil
    end
  end

  def id(_), do: nil

  def options(items), do: Enum.map(items, &{&1.name, &1.id})
  def zones, do: Tzdata.zone_list() |> Enum.sort()

  def errors({:error, %Ecto.Changeset{errors: errors}}) do
    for {field, {message, _}} <- Enum.reverse(errors), into: %{} do
      {to_string(field),
       if(field == :path,
         do: message,
         else: validation_message(message)
       )}
    end
  end

  def errors({:error, {:invalid_field, field}}),
    do: %{to_string(field) => gettext("Проверьте это поле.")}

  def errors({:error, :invalid_email}),
    do: %{"owner_email" => gettext("Введите адрес в формате name@example.com.")}

  def errors(_), do: %{}

  defp validation_message("can't be blank"), do: gettext("Заполните поле.")
  defp validation_message("has already been taken"), do: gettext("Значение уже используется.")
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
