defmodule RitmicaWeb.AdminFields do
  @moduledoc false
  use Phoenix.Component

  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:value, :any, default: nil)
  attr(:type, :string, default: "text")
  attr(:options, :list, default: [])
  attr(:error, :string, default: nil)

  attr(:rest, :global,
    include: ~w(min max step maxlength autocomplete inputmode placeholder list required)
  )

  def field(assigns) do
    ~H"""
    <label class="work-field">
      <span>{@label}</span>
      <textarea :if={@type == "textarea"} name={@name} aria-invalid={@error && "true"} {@rest}>{@value}</textarea>
      <select :if={@type == "select"} name={@name} aria-invalid={@error && "true"} {@rest}>
        <option :for={{label, value} <- @options} value={value} selected={to_string(@value) == to_string(value)}>
          {label}
        </option>
      </select>
      <input :if={@type not in ["textarea", "select"]} type={@type} name={@name} value={@value} aria-invalid={@error && "true"} {@rest} />
      <span :if={@error} class="admin-error">{@error}</span>
    </label>
    """
  end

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
