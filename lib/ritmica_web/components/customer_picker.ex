defmodule RitmicaWeb.CustomerPicker do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.Customers
  alias Ritmica.Customers.{Customer, Phone}
  alias RitmicaWeb.{AdminFields, JournalComponents}

  @fields ~w(first_name last_name phone email)

  attr(:id, :string, required: true)
  attr(:name, :string, default: "q")
  attr(:value, :string, default: "")
  attr(:label, :string, default: nil)
  attr(:error, :string, default: nil)
  attr(:rest, :global, include: ~w(autofocus form placeholder))

  def search(assigns) do
    ~H"""
    <AdminFields.field id={@id} name={@name} value={@value}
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
      hidden={!is_list(@matches)} data-results-ready={to_string(is_list(@matches))}
      data-input-id={@input_id} data-query={String.trim(@query || "")}
      role="group" aria-label={gettext("Результаты поиска клиентов")}>
      <SaladUI.Button.button :for={customer <- @matches || []}
        id={(@result_id_prefix || @id <> "-") <> to_string(customer.id)}
        type="button" variant="outline" class="work-button work-outline customer-picker-result"
        phx-click={@select_event} phx-target={@target} phx-value-id={customer.id} data-admin-edit-change
        disabled={customer.id in @disabled_ids}>
        <span>{customer.name}</span>
        <small :if={Map.has_key?(customer, :candidate)} class="work-hint">{gettext("Подтвердить совпадение · №%{id}", id: customer.id)}</small>
        <small :if={Map.get(customer, :phone)} class="work-hint">{customer.phone}</small>
      </SaladUI.Button.button>
      <p :if={@matches == [] && searchable?(@query)} class="work-hint" role="status">{gettext("Клиент не найден.")}</p>
      <SaladUI.Button.button :if={@matches == [] && @can_create? && searchable?(@query)}
        id={@id <> "-create"} type="button" variant="outline"
        class="work-button work-outline customer-picker-create" phx-click={@create_event}
        phx-target={@target} phx-value-query={@query} data-admin-edit-change>
        <JournalComponents.journal_icon name="plus" />
        {gettext("Создать клиента")}
      </SaladUI.Button.button>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:name, :string, default: nil)
  attr(:values, :map, required: true)
  attr(:errors, :map, default: %{})

  def create_fields(assigns) do
    ~H"""
    <div id={@id} class="customer-picker-create-fields">
      <div>
        <AdminFields.field id={@id <> "-first-name"} name={field_name(@name, "first_name")}
          label={gettext("Имя")} value={@values["first_name"]} error={@errors[:first_name]}
          autocomplete="given-name" maxlength="160" required />
      </div>
      <div>
        <AdminFields.field id={@id <> "-last-name"} name={field_name(@name, "last_name")}
          label={gettext("Фамилия")} value={@values["last_name"]} error={@errors[:last_name]}
          autocomplete="family-name" maxlength="160" />
      </div>
      <div>
        <AdminFields.field id={@id <> "-phone"} name={field_name(@name, "phone")} type="tel"
          label={gettext("Телефон")} value={@values["phone"]} error={@errors[:phone]}
          autocomplete="tel" maxlength="32" required />
      </div>
      <div>
        <AdminFields.field id={@id <> "-email"} name={field_name(@name, "email")} type="email"
          label={gettext("Email")} value={@values["email"]} error={@errors[:email]}
          autocomplete="email" maxlength="254" />
      </div>
    </div>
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
    values = Map.new(normalize(values), fn {field, value} -> {field, String.trim(value)} end)

    name =
      [values["first_name"], values["last_name"]] |> Enum.reject(&(&1 == "")) |> Enum.join(" ")

    attrs = %{"name" => name, "phone" => values["phone"], "contact_email" => values["email"]}

    changeset =
      Customer.changeset(%Customer{}, attrs, [:name, :phone, :contact_email])
      |> Ecto.Changeset.validate_required([:phone])

    errors = customer_errors(changeset)

    if changeset.valid? && values["first_name"] != "",
      do: {:ok, attrs},
      else:
        {:error,
         if(values["first_name"] == "",
           do: Map.put(errors, :first_name, gettext("Введите имя.")),
           else: errors
         )}
  end

  def create_customer(actor, org, branch, values, key) do
    with {:ok, attrs} <- customer_attrs(values),
         {:ok, customer} <- Customers.create(actor, org, branch, attrs, key <> "-customer") do
      {:ok, customer}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, {:customer_fields, customer_errors(changeset)}}

      {:error, errors} when is_map(errors) ->
        {:error, {:customer_fields, errors}}

      error ->
        error
    end
  end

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
        case Phone.normalize(query) do
          {:ok, phone} -> {:phone, phone}
          _ -> {:phone_prefix, String.slice(query, 0, 64)}
        end

      String.contains?(query, "@") ->
        {:email, query}

      true ->
        {:name, query}
    end
  end

  defp field_name(nil, field), do: field
  defp field_name(name, field), do: name <> "[" <> field <> "]"
end
