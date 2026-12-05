defmodule RitmicaWeb.AdminFields do
  @moduledoc false
  use Phoenix.Component

  attr(:title, :string, required: true)
  attr(:context, :string, required: true)
  attr(:heading_id, :string, default: nil)
  slot(:action)

  def page_header(assigns) do
    ~H"""
    <header class="admin-heading admin-page-heading">
      <div>
        <p class="work-hint">{@context}</p>
        <h1 id={@heading_id}>{@title}</h1>
      </div>
      <div :if={@action != []} class="admin-actions">{render_slot(@action)}</div>
    </header>
    """
  end

  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:value, :any, default: nil)
  attr(:type, :string, default: "text")
  attr(:options, :list, default: [])
  attr(:error, :string, default: nil)
  attr(:hint_id, :string, default: nil)

  attr(:rest, :global,
    include: ~w(min max step maxlength autocomplete inputmode placeholder list required)
  )

  def field(assigns) do
    assigns =
      assign(
        assigns,
        :error_id,
        assigns.error && Phoenix.HTML.Form.input_id(nil, assigns.name) <> "-error"
      )

    assigns =
      assign(
        assigns,
        :described_by,
        Enum.join(Enum.reject([assigns.hint_id, assigns.error_id], &is_nil/1), " ")
      )

    ~H"""
    <label class="work-field">
      <span>{@label}</span>
      <SaladUI.Textarea.textarea :if={@type == "textarea"} name={@name} value={@value} aria-label={@error && @label} aria-invalid={@error && "true"} aria-describedby={@described_by != "" && @described_by} {@rest} />
      <select :if={@type == "select"} name={@name} aria-label={@error && @label} aria-invalid={@error && "true"} aria-describedby={@described_by != "" && @described_by} {@rest}>
        <option :for={{label, value} <- @options} value={value} selected={to_string(@value) == to_string(value)}>
          {label}
        </option>
      </select>
      <SaladUI.Input.input :if={@type not in ["textarea", "select"]} type={@type} name={@name} value={@value} aria-label={@error && @label} aria-invalid={@error && "true"} aria-describedby={@described_by != "" && @described_by} {@rest} />
      <span :if={@error} id={@error_id} class="admin-error" role="alert">{@error}</span>
    </label>
    """
  end

  def initials(name) do
    name
    |> String.split()
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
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
      {to_string(field), validation_message(message)}
    end
  end

  def errors({:error, {:invalid_field, field}}), do: %{to_string(field) => "Проверьте это поле."}
  def errors({:error, :invalid_email}), do: %{"owner_email" => "Укажите рабочий email."}
  def errors(_), do: %{}

  defp validation_message("can't be blank"), do: "Заполните поле."
  defp validation_message("has already been taken"), do: "Значение уже используется."
  defp validation_message("must be an IANA time zone"), do: "Выберите часовой пояс IANA."
  defp validation_message("provide a phone number or email"), do: "Укажите телефон или email."
  defp validation_message("provide day or weekday"), do: "Укажите дату или день недели."
  defp validation_message("provide only one"), do: "Укажите только дату или только день недели."
  defp validation_message(_), do: "Проверьте формат и допустимое значение."
end
