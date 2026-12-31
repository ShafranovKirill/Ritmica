defmodule RitmicaWeb.CustomerPicker do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.Customers
  alias RitmicaWeb.{AdminFields, JournalComponents}

  @fields ~w(first_name last_name phone email)

  attr(:id, :string, required: true)
  attr(:name, :string, default: "q")
  attr(:value, :string, default: "")
  attr(:label, :string, default: nil)
  attr(:error, :string, default: nil)
  attr(:rest, :global, include: ~w(autofocus form placeholder maxlength))

  def search(assigns) do
    ~H"""
    <AdminFields.field type="search" id={@id} name={@name} value={@value}
      label={@label || gettext("Поиск клиента")} error={@error} autocomplete="off"
      phx-debounce="250"
      placeholder={gettext("Имя, телефон или email")}
      {@rest} />
    """
  end

  attr(:id, :string, required: true)
  attr(:input_id, :string, required: true)
  attr(:class, :string, default: nil)
  attr(:matches, :list, default: nil)
  attr(:query, :string, default: "")
  attr(:target, :any, required: true)
  attr(:select_event, :string, required: true)
  attr(:create_event, :string, required: true)
  attr(:can_create?, :boolean, default: false)
  attr(:result_id_prefix, :string, default: nil)
  attr(:disabled_ids, :list, default: [])

  def matches(assigns) do
    ~H"""
    <div id={@id} class={["customer-picker-results", @class]} phx-hook="CustomerPickerResults"
      popover="manual" hidden={!is_list(@matches)} data-results-ready={to_string(is_list(@matches))}
      data-input-id={@input_id} data-query={String.trim(@query || "")}
      role="group" aria-label={gettext("Результаты поиска клиентов")}>
      <RitmicaWeb.WorkplaceControls.button :if={is_list(@matches) && @can_create? && searchable?(@query)}
        id={@id <> "-create"} type="button"
        variant="outline" class="customer-picker-create" phx-click={@create_event}
        phx-target={@target} phx-value-query={@query}>
        <JournalComponents.journal_icon name="plus" />
        {gettext("Создать клиента")}
      </RitmicaWeb.WorkplaceControls.button>
      <div class="customer-picker-options">
        <RitmicaWeb.WorkplaceControls.button :for={customer <- @matches || []}
          id={(@result_id_prefix || @id <> "-") <> to_string(customer.id)}
          type="button" variant="outline" class="customer-picker-result"
          phx-click={@select_event} phx-target={@target} phx-value-id={customer.id}
          disabled={customer.id in @disabled_ids}>
          <span>{customer.name}</span>
          <small :if={Map.has_key?(customer, :candidate)} class="work-hint">{gettext("Подтвердить совпадение · №%{id}", id: customer.id)}</small>
          <small :if={Map.get(customer, :phone)} class="work-hint">{RitmicaWeb.Values.phone(customer.phone)}</small>
        </RitmicaWeb.WorkplaceControls.button>
        <p :if={@matches == [] && searchable?(@query)} class="ritmica-empty-inline work-hint" role="status">{gettext("Клиент не найден.")}</p>
      </div>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:name, :string, default: nil)
  attr(:values, :map, required: true)
  attr(:errors, :map, default: %{})

  def create_fields(assigns) do
    ~H"""
    <.duplicate_notice errors={@errors} />
    <div id={@id} class="customer-picker-create-fields">
      <div>
        <AdminFields.field id={@id <> "-first-name"} name={field_name(@name, "first_name")}
          label={gettext("Имя")} value={@values["first_name"]} error={@errors[:first_name]}
          autocomplete="given-name" maxlength="160" />
      </div>
      <div>
        <AdminFields.field id={@id <> "-last-name"} name={field_name(@name, "last_name")}
          label={gettext("Фамилия")} value={@values["last_name"]} error={@errors[:last_name]}
          autocomplete="family-name" maxlength="160" />
      </div>
      <div>
        <.phone_field id={@id <> "-phone"} name={field_name(@name, "phone")}
          value={@values["phone"]} error={@errors[:phone]} />
      </div>
      <div>
        <AdminFields.field id={@id <> "-email"} name={field_name(@name, "email")} type="email"
          label={gettext("Email")} value={@values["email"]} error={@errors[:email]}
          autocomplete="email" maxlength="254" />
      </div>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:name, :string, default: "phone")
  attr(:value, :string, default: nil)
  attr(:error, :string, default: nil)

  def phone_field(assigns) do
    ~H"""
    <AdminFields.field id={@id} name={@name} type="tel" label={gettext("Телефон")}
      value={if @value in [nil, ""], do: "+7", else: @value} error={@error}
      autocomplete="tel" required />
    """
  end

  def search(actor, org, branch, query) when is_binary(query) do
    query = query |> String.trim() |> String.slice(0, 100)

    with true <- searchable?(query),
         {:ok, %{rows: rows}} <- Customers.search(actor, org, branch, criteria(query), 15) do
      extra =
        case criteria(query) do
          {kind, _} = contact when kind in [:phone, :email] ->
            case Customers.candidates(actor, org, branch, contact) do
              {:ok, matches} -> matches
              _ -> []
            end

          _ ->
            []
        end

      {:ok, rows ++ extra}
    else
      false -> {:ok, []}
      error -> error
    end
  end

  def searchable?(query) when is_binary(query) do
    if phone_query?(query),
      do: String.length(String.replace(query, ~r/\D/u, "")) >= 3,
      else: String.length(String.trim(query)) >= 2
  end

  def searchable?(_), do: false

  def phone_query?(query) when is_binary(query), do: Regex.match?(~r/\A[+0-9 ().-]+\z/u, query)
  def phone_query?(_), do: false

  def prefill(query) when is_binary(query) do
    query = String.trim(query)

    cond do
      phone_query?(query) ->
        normalize(%{"phone" => query})

      String.contains?(query, "@") ->
        normalize(%{"email" => query})

      true ->
        [first | rest] = String.split(query, ~r/\s+/u, parts: 2)
        normalize(%{"first_name" => first, "last_name" => List.first(rest)})
    end
  end

  def prefill(_), do: normalize(%{})

  def normalize(params) when is_map(params) do
    Map.new(@fields, fn field ->
      {field, if(is_binary(params[field]), do: params[field], else: "")}
    end)
  end

  def normalize(_), do: normalize(%{})

  def customer_attrs(values) do
    with {:ok, attrs, _} <- customer_with_phone(values), do: {:ok, attrs}
  end

  def customer_with_phone(values) do
    values = Map.new(normalize(values), fn {field, value} -> {field, String.trim(value)} end)

    name =
      [values["first_name"], values["last_name"]] |> Enum.reject(&(&1 == "")) |> Enum.join(" ")

    attrs = %{"name" => name, "phone" => values["phone"], "contact_email" => values["email"]}

    case contact_attrs(attrs) do
      {:ok, attrs} -> {:ok, attrs, attrs["phone"]}
      {:error, changeset} -> {:error, customer_errors(changeset)}
    end
  end

  def contact_attrs(attrs, international \\ false) do
    attrs = optional_name(attrs)
    changeset = Customers.contact_changeset(attrs)

    changeset =
      if international,
        do: changeset,
        else: Ecto.Changeset.validate_format(changeset, :phone, ~r/\A\+7[0-9]{10}\z/)

    if changeset.valid?,
      do: {:ok, Map.put(attrs, "phone", Ecto.Changeset.get_field(changeset, :phone))},
      else: {:error, changeset}
  end

  def optional_name(attrs) do
    if is_nil(attrs["name"]) or (is_binary(attrs["name"]) and String.trim(attrs["name"]) == ""),
      do: Map.put(attrs, "name", "Без имени"),
      else: attrs
  end

  def new_input(values) do
    case customer_attrs(values) do
      {:ok, attrs} -> {:new, attrs}
      {:error, errors} -> {:invalid, errors}
    end
  end

  def duplicate_message, do: gettext("Клиент с таким номером уже существует.")

  def duplicate_notice(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.toast :if={@errors[:duplicate]} kind="error"
      id={"customer-duplicate-#{@errors.duplicate}"}>{@errors.phone}</RitmicaWeb.WorkplaceControls.toast>
    """
  end

  def result({:error, :customer_exists}),
    do:
      {:error,
       {:customer_fields,
        %{phone: duplicate_message(), duplicate: System.unique_integer([:positive])}}}

  def result({:error, {:customer_fields, %Ecto.Changeset{} = changeset}}),
    do: {:error, {:customer_fields, customer_errors(changeset)}}

  def result(other), do: other

  defp customer_errors(changeset) do
    changeset.errors
    |> Enum.flat_map(fn
      {:name, _} ->
        [{:first_name, gettext("Имя и фамилия должны содержать не более 160 символов.")}]

      {:phone, _} ->
        [{:phone, gettext("Введите корректный номер телефона.")}]

      {:contact_email, _} ->
        [{:email, gettext("Введите корректный email.")}]

      _ ->
        []
    end)
    |> Map.new()
  end

  defp criteria(query) do
    cond do
      phone_query?(query) ->
        Customers.phone_criterion(query)

      String.contains?(query, "@") ->
        {:email, query}

      true ->
        {:name, query}
    end
  end

  defp field_name(nil, field), do: field
  defp field_name(name, field), do: name <> "[" <> field <> "]"
end
