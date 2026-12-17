defmodule RitmicaWeb.OperationsLive.CustomerCard do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  alias Ritmica.{CRM, Customers, EmailContacts, Notes}
  alias Ritmica.Scheduling.Journal
  alias RitmicaWeb.{AdminFields, GrowthLive, NetworkWorkspace, OperationsLive}
  alias RitmicaWeb.OperationsLive.CustomerEditor

  @crm_filters ~w(section branch name branch_id category_id stage segment after page sort campaign status)
  @crm_keys Enum.map(@crm_filters, &("crm_" <> &1))
  @return_keys ~w(q cursor sort tab before network_return network_source customer_history_return) ++
                 @crm_keys
  @visit_keys Enum.map(@return_keys, &("client_" <> &1))

  def crm_keys, do: @crm_keys
  def visit_keys, do: @visit_keys

  @first_cursor 9_223_372_036_854_775_807

  embed_templates("customer_card.html", suffix: "_template")

  attr(:actor, :integer, required: true)
  attr(:work_token, :string, required: true)
  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:list_params, :map, required: true)
  attr(:draft, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:form_key, :string, required: true)
  attr(:editor_id, :string, required: true)
  def customer_card(assigns), do: customer_card_template(assigns)

  def visit_path(org, visit, client, params) do
    query =
      params
      |> Map.take(@return_keys)
      |> Map.new(fn {key, value} -> {"client_" <> key, value} end)
      |> Map.put("from_client", to_string(client))
      |> URI.encode_query()

    "/admin/organizations/#{org}/visits/#{visit}?#{query}"
  end

  def return_params(params, client) do
    for key <- @return_keys,
        value = params["client_" <> key],
        value != nil,
        into: %{"client" => client},
        do: {key, value}
  end

  defp source_return(org, %{"network_source" => "records"} = params) do
    if path = NetworkWorkspace.record_return(org, :records, params),
      do: {path, gettext("К записям организации")}
  end

  defp source_return(org, %{"customer_history_return" => _} = params) do
    if path = NetworkWorkspace.record_return(org, :customer_history, params),
      do: {path, gettext("История клиента")}
  end

  defp source_return(org, params) do
    if path = NetworkWorkspace.record_return(org, :customers, params),
      do: {path, gettext("К клиентам организации")},
      else: crm_return(org, params)
  end

  defp crm_return(org, %{"crm_section" => section} = params)
       when section in ["segments", "funnel", "loyalty", "campaigns"] do
    {section, label} =
      case section do
        "segments" -> {:segments, gettext("К сегменту")}
        "funnel" -> {:funnel, gettext("К воронке")}
        "loyalty" -> {:loyalty, gettext("К списку скидок")}
        "campaigns" -> {:campaigns, gettext("К кампании")}
      end

    if Keyword.has_key?(GrowthLive.crm_sections(org), section) do
      filters =
        for key <- @crm_filters -- ~w(section branch),
            value = params["crm_" <> key],
            is_binary(value),
            into: %{},
            do: {key, value}

      {GrowthLive.path(org.id, section, id(params["crm_branch"]), filters), label}
    end
  end

  defp crm_return(_, _), do: nil

  def load(data, actor, %{"client" => raw} = params) do
    %{org: org, branch: branch} = data
    customer_id = id(raw)

    with {:ok, %{branch_id: branch_id} = customer} when branch_id == branch.id <-
           Customers.get(actor, org.id, customer_id),
         {:ok, people} <- Journal.performers(actor, org.id, branch.id),
         {:ok, page} <-
           Journal.customer_visits(
             actor,
             org.id,
             customer_id,
             id(params["before"]) || @first_cursor
           ),
         {:ok, notes} <- Notes.customer_notes(actor, org.id, customer_id),
         {:ok, consents} <- customer_consents(actor, org, customer) do
      email =
        case EmailContacts.staff_status(actor, org.id, customer_id) do
          {:ok, contact} -> contact
          _ -> nil
        end

      {:ok,
       %{
         client: customer,
         people: people,
         visits: page,
         notes: notes,
         consents: consents,
         email: email,
         loyalty: client_loyalty(actor, org, customer, params)
       }}
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  defp client_loyalty(actor, org, customer, %{"tab" => "loyalty"}) do
    with [_ | _] <- GrowthLive.crm_sections(org),
         {:ok, categories} <- CRM.categories(actor, org.id),
         {:ok, balance} <- CRM.bonus_balance(actor, org.id, customer.id) do
      Map.put(balance, :categories, categories)
    else
      _ -> nil
    end
  end

  defp client_loyalty(_, _, _, _), do: nil

  defp client_tabs(org) do
    [{"visits", gettext("Визиты")}, {"notes", gettext("Заметки")}] ++
      if(contacts?(org), do: [{"contacts", gettext("Контакты и согласия")}], else: []) ++
      if(manager?(org), do: [{"edit", gettext("Данные клиента")}], else: []) ++
      if(GrowthLive.crm_sections(org) != [], do: [{"loyalty", gettext("CRM и бонусы")}], else: [])
  end

  defp client_tab(params), do: params["tab"] || "visits"

  defp consent_label("marketing"), do: gettext("Маркетинг")
  defp consent_label("service_contact"), do: gettext("Сервисные сообщения")
  defp consent_label(purpose), do: purpose

  defp customer_consents(actor, org, customer) do
    if contacts?(org), do: Customers.list_consents(actor, org.id, customer.id), else: {:ok, []}
  end

  defp booking_status(%{status: status, attendance: attendance, payment_hold: hold}) do
    case {status, attendance, hold} do
      {:confirmed, _, true} -> gettext("Ожидает оплаты")
      {:confirmed, :arrived, _} -> gettext("Пришёл")
      {:confirmed, :acknowledged, _} -> gettext("Подтвердил")
      {:confirmed, _, _} -> gettext("Подтверждён")
      {:cancelled, _, _} -> gettext("Отменён")
      {:completed, _, _} -> gettext("Завершён")
      {:no_show, _, _} -> gettext("Неявка")
      _ -> to_string(status)
    end
  end

  defp time(value, zone),
    do: value |> DateTime.shift_zone!(zone) |> Elixir.Calendar.strftime("%d.%m.%Y %H:%M")

  defp contacts?(%{role: :owner}), do: true
  defp contacts?(org), do: org.view_contacts
  defp manager?(org), do: org.role in [:admin, :owner]
end
