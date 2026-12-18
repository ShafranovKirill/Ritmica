defmodule RitmicaWeb.FinanceLive.SectionData do
  @moduledoc false
  alias RitmicaWeb.FinanceLive.{Issue, Ledger}
  alias Ritmica.{Passes, Certificates}
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [id: 1]
  alias Ritmica.{Access, BenefitTypes, Catalog, Customers, Organizations, Payments, Registries}
  alias RitmicaWeb.NetworkWorkspace

  def manager?(org), do: org.role in [:owner, :admin]

  def parse_status(raw, statuses),
    do: Enum.find_value(statuses, fn {key, _} -> if to_string(key) == raw, do: key end)

  defp localized_finance(),
    do: [
      payments: gettext("Финансовые операции"),
      cash: gettext("Счета и кассы"),
      receipts: gettext("Чеки"),
      checkout: gettext("Приём оплаты")
    ]

  defp localized_benefits(),
    do: [
      types: gettext("Виды"),
      passes: gettext("Выданные абонементы"),
      certificates: gettext("Выданные сертификаты")
    ]

  def localized_statuses(),
    do: [
      pending: gettext("Ожидает подтверждения"),
      succeeded: gettext("Подтверждено"),
      canceled: gettext("Отменено"),
      review: gettext("На сверке")
    ]

  def localized_benefit_statuses(),
    do: [
      available: gettext("Действует"),
      depleted: gettext("Исчерпан"),
      expired: gettext("Истёк")
    ]

  def read_finance_sections(org) do
    if manager?(org) and Ritmica.Permissions.available?(org, :finance) and
         :payments in org.enabled_blocks do
      Enum.reject(localized_finance(), fn {key, _} -> key == :checkout and org.role != :owner end)
    else
      []
    end
  end

  def read_benefit_sections(org) do
    if manager?(org) and Ritmica.Permissions.available?(org, :finance) and
         :passes_and_gift_cards in org.enabled_blocks,
       do: localized_benefits(),
       else: []
  end

  def load(%{actor: actor, params: params} = a) do
    org_id = id(params["org"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <-
           a.live_action != :network_catalog or
             (NetworkWorkspace.loyalty?(org) and params["kind"] in ["pass", "certificate"]),
         {section, title} <-
           Enum.find(
             read_finance_sections(org) ++ read_benefit_sections(org),
             fn {section, _} -> to_string(section) == params["section"] end
           ),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         {:ok, branch} <- select_branch(branches, params["branch"], a.live_action),
         working_branches = branches,
         {:ok, branches} <-
           if(a.live_action == :network_catalog,
             do: Organizations.list_branches(actor, org_id, :shared_benefits),
             else: {:ok, branches}
           ),
         {:ok, content} <- load_section(section, org, branch, a) do
      {:ok,
       Map.merge(content, %{
         org: org,
         branch: branch,
         branches: branches,
         working_branches: working_branches,
         title:
           if(section == :types && params["kind"] in ["certificate", "pass"],
             do: catalog_title(params["kind"]),
             else: title
           ),
         section: section
       })}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  def catalog_title("certificate"), do: gettext("Сертификаты")
  def catalog_title("pass"), do: gettext("Абонементы")

  defp select_branch(branches, raw, :network_catalog),
    do: {:ok, NetworkWorkspace.source(branches, raw)}

  defp select_branch(branches, nil, _), do: Access.found(List.first(branches))
  defp select_branch(branches, raw, _), do: Access.found(Enum.find(branches, &(&1.id == id(raw))))

  defp load_section(:checkout, org, _, a), do: Payments.checkout_settings(a.actor, org.id)

  defp load_section(:types, org, branch, a) do
    network? = a.live_action == :network_catalog
    kind = a.params["kind"] || a.params["new"]
    owner = unless network?, do: branch.id

    with {:ok, page} <-
           BenefitTypes.directory_page(
             a.actor,
             org.id,
             owner,
             kind,
             a.params["sort"],
             a.params["page"],
             id(a.params["edit"]),
             a.params["name"]
           ),
         {:ok, services} <-
           if(network?,
             do: Catalog.benefit_service_options(a.actor, org.id),
             else: Catalog.branch_services(a.actor, org.id, branch.id)
           ) do
      categories =
        if !network? && (a.params["new"] || a.params["edit"]) do
          case Catalog.branch_categories(a.actor, org.id, branch.id) do
            {:ok, rows} -> rows
            _ -> []
          end
        else
          []
        end

      items =
        Enum.map(services, fn service ->
          category = Enum.find(categories, &(&1.id == service.category_id))
          %{id: service.id, name: service.name, category_id: category && category.id}
        end)

      {:ok,
       Map.put(
         Map.merge(page, %{services: items, categories: categories}),
         if(network?, do: :catalog, else: :local_kind),
         kind
       )}
    end
  end

  defp load_section(section, org, branch, a) when section in [:cash, :payments, :receipts] do
    filters = RitmicaWeb.PeriodFilters.default(a.params, branch.time_zone, "from", "until")
    values = Map.take(filters, ~w(from until))

    case Ledger.load(section, org, branch, a.actor, filters) do
      {:ok, data} ->
        {:ok, Map.put(data, :period_filters, values)}

      {:error, {:invalid_period, field, message}} ->
        {:ok, %{rows: [], period_errors: %{field => message}, period_filters: values}}

      result ->
        result
    end
  end

  defp load_section(section, org, branch, a) when section in [:passes, :certificates] do
    key = {a.actor, org, branch.id, section, Map.drop(a.params, ["tab", "history_page"])}
    previous = a.data
    reuse = previous && previous[:benefit_key] == key

    cond do
      reuse && a.load_mode == :search && !a.params["new"] ->
        with {:ok, people} <- filter_people(a, org, branch) do
          {:ok, %{previous | people: people, people_query: a.search}}
        end

      reuse && a.load_mode == :patch && a.params["detail"] && !a.params["new"] &&
          previous.people_query == a.search ->
        item = detail(a.actor, org.id, branch.id, section, a.params)

        if same_product?(previous.detail, item) do
          {:ok, %{previous | detail: item}}
        else
          benefit_page(section, org, branch, a, key, item)
        end

      true ->
        benefit_page(
          section,
          org,
          branch,
          a,
          key,
          detail(a.actor, org.id, branch.id, section, a.params)
        )
    end
  end

  defp same_product?(%{pass: p, customer_name: name}, %{pass: p, customer_name: name}), do: true

  defp same_product?(%{certificate: c, customer_name: name}, %{
         certificate: c,
         customer_name: name
       }),
       do: true

  defp same_product?(_, _), do: false

  defp benefit_page(section, org, branch, a, key, item) do
    opts = %{
      branch_id: branch.id,
      direction: if(a.params["sort"] == "newest", do: :desc, else: :asc),
      after_id: id(a.params["after"]) || 0,
      customer_id: id(a.params["customer"]),
      status: parse_status(a.params["status"], localized_benefit_statuses())
    }

    issuing = a.params["new"] in ["issue", "sell"]

    with {:ok, page} <- Registries.list(a.actor, org.id, section, opts),
         {:ok, types} <-
           if(issuing, do: BenefitTypes.list(a.actor, org.id, branch.id), else: {:ok, []}),
         {:ok, people} <- if(issuing, do: {:ok, []}, else: filter_people(a, org, branch)) do
      stores =
        if section == :passes and :payments in org.enabled_blocks do
          case Payments.stores(a.actor, org.id, :staff) do
            {:ok, stores} -> Enum.filter(stores, & &1.active)
            _ -> []
          end
        else
          []
        end

      {:ok,
       Map.merge(page, %{
         benefit_key: key,
         types: types,
         stores: stores,
         people: people,
         people_query: a.search,
         detail: item
       })}
    end
  end

  defp filter_people(a, org, branch) do
    with {:ok, page} <- Customers.search(a.actor, org.id, branch.id, {:name, a.search}, 30) do
      {:ok,
       Issue.selected_customer(page.rows, a.actor, org.id, branch.id, id(a.params["customer"]))}
    end
  end

  defp detail(actor, org, branch, section, %{"detail" => raw} = params) do
    type = if section == :passes, do: :pass, else: :certificate

    with record when is_integer(record) <- id(raw),
         {:ok, item} <- Payments.benefit_card(actor, org, branch, type, record) do
      if params["tab"] == "history" do
        module = if type == :pass, do: Passes, else: Certificates

        case module.history_page(actor, org, record, params["history_page"]) do
          {:ok, %{selling_branch_id: ^branch} = history} -> Map.merge(item, history)
          _ -> :missing
        end
      else
        item
      end
    else
      _ -> :missing
    end
  end

  defp detail(_, _, _, _, _), do: nil
end
