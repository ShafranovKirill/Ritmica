defmodule RitmicaWeb.OperationsLive.CustomerCard do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  alias Ritmica.{CRM, Customers, Registries}
  alias RitmicaWeb.{AdminFields, GrowthNavigation, NetworkWorkspace, OperationsNavigation}
  alias RitmicaWeb.OperationsLive.CustomerEditor

  @first_cursor 9_223_372_036_854_775_807

  embed_templates("customer_card.html", suffix: "_template")

  attr(:actor, :integer, required: true)
  attr(:work_token, :string, required: true)
  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:list_params, :map, required: true)
  attr(:draft, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:route, :any, default: nil)
  attr(:panel_back, :any, default: nil)
  attr(:journal, :map, default: nil)
  attr(:trigger, :string, default: nil)
  attr(:fallback_trigger, :string, default: nil)
  attr(:quick_edit, :boolean, default: false)
  attr(:explain_classification, :boolean, default: false)
  attr(:source_label, :string, default: nil)
  attr(:feedback, :string, default: nil)
  attr(:editor_id, :string, required: true)
  def customer_card(assigns), do: customer_card_template(assigns)

  defp visit_link(%{base: base, branch: branch}, branch, id, _org, _trail),
    do: [patch: RitmicaWeb.DrawerPaths.path(base, :visit, id), replace: true]

  defp visit_link(_, branch, id, org, trail),
    do: [navigate: RitmicaWeb.TableLinks.link(org, branch, :booking, id, trail)]

  def return_params(params, client) do
    for key <- RitmicaWeb.CustomerReturn.return_keys(),
        value = params["client_" <> key],
        value != nil,
        into: %{"client" => client},
        do: {key, value}
  end

  defp back_to_source(actor, org, params) do
    case RitmicaWeb.EntityTrail.pop(actor, org, params) do
      {:schedule, path} -> {path, gettext("К занятию")}
      {:booking, path} -> {path, gettext("К визиту")}
      _ -> source_return(org, params)
    end
  end

  defp source_return(org, %{"from_schedule" => raw}) do
    if path = RitmicaWeb.EntityDrawer.return_path(org.id, raw, :schedule),
      do: {path, gettext("К занятию")}
  end

  defp source_return(org, %{"network_source" => "records"} = params) do
    if path = NetworkWorkspace.record_return(org, :records, params),
      do: {path, gettext("К записям компании")}
  end

  defp source_return(org, %{"customer_history_return" => _} = params) do
    if path = NetworkWorkspace.record_return(org, :customer_history, params),
      do: {path, gettext("История клиента")}
  end

  defp source_return(org, params) do
    if path = NetworkWorkspace.record_return(org, :customers, params),
      do: {path, gettext("К клиентам компании")},
      else: crm_return(org, params)
  end

  defp crm_return(org, %{"crm_section" => section} = params)
       when section in ["bonuses", "categories", "segments", "funnel", "loyalty", "campaigns"] do
    section = String.to_existing_atom(section)
    label = source_label(section)

    if Keyword.has_key?(GrowthNavigation.crm_sections(org), section) do
      filters =
        for key <- RitmicaWeb.CustomerReturn.crm_filters() -- ~w(section branch),
            value = params["crm_" <> key],
            is_binary(value),
            into: %{},
            do: {key, value}

      {GrowthNavigation.path(org.id, section, id(params["crm_branch"]), filters), label}
    end
  end

  defp crm_return(_, _), do: nil

  def source_label(:bonuses), do: gettext("К бонусам")
  def source_label(:categories), do: gettext("К категории")
  def source_label(:segments), do: gettext("К сегменту")
  def source_label(:funnel), do: gettext("К воронке")
  def source_label(:loyalty), do: gettext("К списку скидок")
  def source_label(:campaigns), do: gettext("К кампании")

  def save("classify-customer", %{"stage" => stage, "category" => raw}, actor, org, client) do
    category = id(raw)

    if Enum.any?(GrowthNavigation.stages(), fn {_, key} -> key == stage end) and
         (raw == "" or is_integer(category)) do
      CRM.classify(actor, org, client, category, stage)
    else
      {:error, :invalid_input}
    end
  end

  def save("save-consent", params, actor, org, client) do
    Customers.record_contact_consent(
      actor,
      org,
      client,
      Map.take(params, ~w(purpose policy_version granted))
    )
  end

  def save(_, _, _, _, _), do: {:error, :invalid_input}

  def saved("classify-customer"),
    do: {"customer-classification", gettext("Категория и этап сохранены.")}

  def saved("save-consent"), do: {"customer-consent", gettext("Согласие записано.")}

  def load_overlay(_, _, card, _) when not is_map_key(card, "client"), do: {:ok, nil}

  def load_overlay(actor, data, card, trail) do
    with true <- Ritmica.Permissions.available?(data.org, :customers),
         %{id: branch_id} = branch <-
           Enum.find(data.branches, &(&1.id == AdminFields.id(card["client_branch"]))),
         base = %{org: data.org, branch: branch, trail: trail},
         {:ok, details} <- load(base, actor, card),
         {:ok, people} <-
           if(card["tab"] == "edit",
             do: Ritmica.Scheduling.journal_performers(actor, data.org.id, branch_id),
             else: {:ok, []}
           ) do
      {:ok, base |> Map.merge(details) |> Map.put(:people, people)}
    else
      _ -> {:error, :not_found}
    end
  end

  def submit(
        %{assigns: %{customer: %{client: client, org: org}}} = socket,
        event,
        params,
        refresh
      ) do
    {form, notice} = saved(event)

    case save(event, params, socket.assigns.actor, org.id, client.id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(card_feedback: notice, card_errors: %{}, draft: %{})
         |> Phoenix.LiveView.push_event("editor:saved", %{id: form, reset: true})
         |> refresh.()}

      {:error, reason} = error ->
        {:noreply,
         socket
         |> assign(
           card_feedback: RitmicaWeb.OperationMessages.message(reason),
           card_errors: AdminFields.errors(error),
           draft: params
         )
         |> Phoenix.LiveView.push_event("editor:invalid", %{id: form})}
    end
  end

  def load(data, actor, %{"client" => raw} = params) do
    %{org: org, branch: branch} = data
    customer_id = id(raw)
    contacts = params["tab"] == "contacts" && contacts?(org)

    with {:ok, %{branch_id: branch_id} = customer} when branch_id == branch.id <-
           Customers.get(actor, org.id, customer_id),
         {:ok, page} <- visits(actor, org, customer_id, params),
         {:ok, benefits} <- benefits(actor, org, branch, customer_id, params),
         {:ok, consents} <-
           if(contacts,
             do: Customers.consent_page(actor, org.id, customer.id, params["entries_page"]),
             else: {:ok, []}
           ) do
      email =
        case contacts && Customers.service_email_status(actor, org.id, customer_id) do
          {:ok, contact} -> contact
          _ -> nil
        end

      loyalty = client_loyalty(actor, org, customer, params)

      {:ok,
       %{
         client: customer,
         category_name: client_category(actor, org, customer, loyalty),
         back: back_to_source(actor, org, params),
         standalone: params["standalone"] == "1",
         benefits: benefits,
         visits: page,
         consents: consents,
         email: email,
         loyalty: loyalty
       }}
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  defp client_category(actor, org, customer, loyalty) do
    cond do
      GrowthNavigation.crm_sections(org) == [] ->
        nil

      is_nil(customer.category_id) ->
        gettext("Без категории")

      loyalty ->
        Enum.find_value(loyalty.categories, &(&1.id == customer.category_id && &1.name))

      true ->
        case CRM.category_name(actor, org.id, customer.category_id) do
          {:ok, name} -> name
          _ -> nil
        end
    end
  end

  defp visits(actor, org, customer, params) do
    if client_tab(params, org) == "visits" do
      Ritmica.Scheduling.customer_visits(
        actor,
        org.id,
        customer,
        id(params["before"]) || @first_cursor
      )
    else
      {:ok, nil}
    end
  end

  defp benefits(actor, org, branch, customer, %{"tab" => "products"}) do
    if products?(org) do
      opts = %{branch_id: branch.id, customer_id: customer, direction: :desc, limit: 10}

      with {:ok, passes} <- Registries.list(actor, org.id, :passes, opts),
           {:ok, certificates} <- Registries.list(actor, org.id, :certificates, opts) do
        {:ok, [passes: passes, certificates: certificates]}
      end
    else
      {:ok, nil}
    end
  end

  defp benefits(_, _, _, _, _), do: {:ok, nil}

  defp products?(org),
    do:
      manager?(org) && :passes_and_gift_cards in org.enabled_blocks &&
        Ritmica.Permissions.available?(org, :finance)

  defp client_loyalty(actor, org, customer, %{"tab" => "loyalty"} = params) do
    with [_ | _] <- GrowthNavigation.crm_sections(org),
         {:ok, categories} <- CRM.categories(actor, org.id),
         {:ok, balance} <- CRM.bonus_page(actor, org.id, customer.id, params["entries_page"]) do
      Map.put(balance, :categories, categories)
    else
      _ -> nil
    end
  end

  defp client_loyalty(_, _, _, _), do: nil

  defp client_tabs(org) do
    [{"visits", gettext("Визиты")}] ++
      if(products?(org), do: [{"products", gettext("Абонементы и сертификаты")}], else: []) ++
      if(contacts?(org), do: [{"contacts", gettext("Контакты и согласия")}], else: []) ++
      if(GrowthNavigation.crm_sections(org) != [],
        do: [{"loyalty", gettext("CRM и бонусы")}],
        else: []
      )
  end

  defp client_tab(params, org) do
    tab = params["tab"]

    cond do
      tab == "notes" && Ritmica.Permissions.available?(org, :notes) -> tab
      tab == "edit" && manager?(org) -> tab
      List.keymember?(client_tabs(org), tab, 0) -> tab
      true -> "visits"
    end
  end

  defp consent_label("marketing"), do: gettext("Маркетинг")
  defp consent_label("service_contact"), do: gettext("Сервисные сообщения")
  defp consent_label(purpose), do: purpose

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
    do: RitmicaWeb.Values.local(value, zone)

  defp contacts?(%{role: :owner}), do: true
  defp contacts?(org), do: org.view_contacts
  defp manager?(org), do: org.role in [:admin, :owner]
end
