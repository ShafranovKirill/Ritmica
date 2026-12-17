defmodule RitmicaWeb.FinanceLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, booking_price: 2]

  alias Ritmica.{Access, BenefitTypes, Catalog, Certificates, Customers, Organizations, Passes}
  alias Ritmica.{Payments, Registries}
  alias RitmicaWeb.FinanceLive.{Issue, Ledger, RefundForm}
  alias RitmicaWeb.NetworkWorkspace
  alias Ritmica.Payments.Fiscal
  alias Ritmica.Scheduling.Calendar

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

  defp localized_statuses(),
    do: [
      pending: gettext("Ожидает подтверждения"),
      succeeded: gettext("Подтверждено"),
      canceled: gettext("Отменено"),
      review: gettext("На сверке")
    ]

  defp localized_benefit_statuses(),
    do: [
      available: gettext("Действует"),
      depleted: gettext("Исчерпан"),
      expired: gettext("Истёк")
    ]

  def finance_sections(org) do
    if manager?(org) and Ritmica.Permissions.available?(org, :finance) and
         :payments in org.enabled_blocks do
      Enum.reject(localized_finance(), fn {key, _} -> key == :checkout and org.role != :owner end)
    else
      []
    end
  end

  def benefit_sections(org) do
    if manager?(org) and Ritmica.Permissions.available?(org, :finance) and
         :passes_and_gift_cards in org.enabled_blocks,
       do: localized_benefits(),
       else: []
  end

  defp manager?(org), do: org.role in [:owner, :admin]

  def path(org, section, branch, params \\ %{}) do
    finance_path(org, section, branch, params)
  end

  def catalog_path(org, kind, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    "/admin/organizations/#{org}/network/loyalty/#{kind}" <>
      if(map_size(query) == 0, do: "", else: "?" <> URI.encode_query(query))
  end

  defp finance_path(org, section, branch, params) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    "/admin/organizations/#{org}/finance/#{section}" <>
      if(map_size(query) == 0, do: "", else: "?" <> URI.encode_query(query))
  end

  @impl true
  def mount(_, _, socket) do
    {:ok,
     assign(socket,
       data: nil,
       notice: nil,
       error: nil,
       draft: %{},
       search: "",
       key: Ecto.UUID.generate(),
       statuses: localized_statuses(),
       benefit_statuses: localized_benefit_statuses()
     )}
  end

  @impl true
  def handle_params(params, uri, socket) do
    {params, trail} = RitmicaWeb.PageTrail.read(params, uri, socket.assigns.actor)
    socket = assign(socket, :trail, trail)

    params =
      if socket.assigns.live_action == :network_catalog do
        params |> Map.take(~w(org branch kind new op edit)) |> Map.put("section", "types")
      else
        Map.filter(params, fn {_, value} -> is_binary(value) end)
      end

    {:noreply,
     socket
     |> assign(
       params: params,
       error: nil,
       notice: Phoenix.Flash.get(socket.assigns.flash, :info),
       draft: %{},
       search: "",
       key: action_key(params)
     )
     |> clear_flash(:info)
     |> refresh(:patch)
     |> prepare_type_editor()
     |> redirect_catalog()}
  end

  defp redirect_catalog(
         %{assigns: %{live_action: :network_catalog, data: %{org: org} = d, params: params}} =
           socket
       ) do
    case d.branch || List.first(d.working_branches) do
      nil ->
        assign(socket, data: nil, load_error: message(:forbidden))

      b ->
        push_navigate(socket,
          to: path(org.id, :types, b.id, Map.take(params, ~w(kind edit new op))),
          replace: true
        )
    end
  end

  defp redirect_catalog(socket), do: socket

  defp action_key(params) do
    case Ecto.UUID.cast(params["op"]) do
      {:ok, key} -> key
      _ -> Ecto.UUID.generate()
    end
  end

  @impl true
  def handle_info({:empty_registry, current, to}, socket),
    do: RitmicaWeb.Pagination.recover(socket, current, to)

  def handle_info(:workplace_access_changed, socket) do
    {:noreply,
     socket
     |> RitmicaWeb.PageTrail.reset()
     |> assign(data: nil, draft: %{}, search: "", key: Ecto.UUID.generate())
     |> refresh()}
  end

  def handle_info(:finance_record_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event("search", %{"q" => query}, %{assigns: %{data: %{section: section}}} = socket)
      when section in [:passes, :certificates] and is_binary(query) and byte_size(query) <= 640 do
    {:noreply, socket |> assign(search: query) |> refresh(:search)}
  end

  # A filter only changes the URL. handle_params authenticates and loads the new page.
  def handle_event(
        "filters",
        values,
        %{assigns: %{data: %{section: section}, live_action: :finance}} = socket
      )
      when section in [:passes, :certificates] do
    {:noreply, command("filters", values, socket)}
  end

  def handle_event(
        "draft",
        %{"values" => values},
        %{assigns: %{data: %{section: :types}}} = socket
      ) do
    {:noreply, assign(socket, draft: values, error: nil)}
  end

  def handle_event(event, params, socket) do
    socket = refresh(socket)
    {:noreply, if(socket.assigns.data, do: command(event, params, socket), else: socket)}
  end

  defp refresh(socket, mode \\ :reload) do
    %{actor: actor} = a = socket.assigns

    case load(Map.put(a, :load_mode, mode)) do
      {:ok, %{detail: :missing, section: section} = data}
      when section in [:passes, :certificates] and is_map_key(a.params, "via") ->
        target =
          case RitmicaWeb.EntityTrail.pop(actor, data.org, a.params) do
            {:customer, url} -> url
            _ -> towards(data, a.params)
          end

        push_navigate(socket, to: target, replace: true)

      {:ok, data} ->
        assign(socket, data: Map.put(data, :trail, socket.assigns.trail), load_error: nil)

      {:error, error} ->
        assign(socket, data: nil, load_error: message(error))
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, load_error: gettext("Ошибка загрузки. Повторите запрос."))
  end

  defp load(%{actor: actor, params: params} = a) do
    org_id = id(params["org"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <-
           a.live_action != :network_catalog or
             (NetworkWorkspace.loyalty?(org) and params["kind"] in ["pass", "certificate"]),
         {section, title} <-
           Enum.find(
             finance_sections(org) ++ benefit_sections(org),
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

  defp catalog_title("certificate"), do: gettext("Сертификаты")
  defp catalog_title("pass"), do: gettext("Абонементы")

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
      status: status(a.params["status"], localized_benefit_statuses())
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
         {:ok, item} <- Payments.BenefitCard.get(actor, org, branch, type, record) do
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

  defp command(
         "type-visibility",
         %{"visible" => state},
         %{
           assigns: %{
             actor: actor,
             params: %{"edit" => key} = params,
             data:
               %{section: :types, branch: %{id: branch}, selected: %BenefitTypes.Type{} = item} =
                 data
           }
         } = socket
       )
       when state in ["true", "false"] do
    with true <- item.id == id(key),
         {:ok, _} <-
           Ritmica.LoyaltyScope.visibility(
             actor,
             data.org.id,
             branch,
             BenefitTypes.Type,
             item.id,
             state == "true"
           ) do
      socket |> put_flash(:info, gettext("Сохранено.")) |> push_patch(to: towards(data, params))
    else
      {:error, reason} -> assign(socket, error: message(reason))
      _ -> assign(socket, error: message(:not_found))
    end
  end

  defp command(
         "type-sort",
         %{"sort" => sort} = filters,
         %{assigns: %{data: %{section: :types} = data, params: params}} = socket
       )
       when sort in ["", "name", "kind", "reverse", "lowest", "highest"] do
    values = filters |> Map.take(~w(name sort)) |> Map.reject(fn {_, v} -> v == "" end)
    push_patch(socket, to: towards(data, Map.take(params, ~w(kind)), values))
  end

  defp command("filters", values, %{assigns: %{data: data, live_action: :finance}} = socket) do
    params =
      values
      |> Map.take(~w(from until status customer actor operation source sort))
      |> Map.reject(fn {_, v} -> v == "" end)
      |> RitmicaWeb.PeriodFilters.preserve_clear(values, "from", "until")

    push_patch(socket, to: path(data.org.id, data.section, data.branch.id, params))
  end

  defp command("draft", %{"values" => values}, socket), do: assign(socket, draft: values)

  defp command(
         "save-policy",
         %{"values" => values},
         %{assigns: %{data: %{section: :checkout, org: org, services: services}}} = socket
       ) do
    with service when is_integer(service) <- id(socket.assigns.params["detail"]),
         true <- Enum.any?(services, &(&1.id == service)),
         {:ok, terms} <- policy(values) do
      write(socket, values, Payments.set_prepaid(socket.assigns.actor, org.id, service, terms))
    else
      _ -> assign(socket, error: message(:invalid_input), draft: values)
    end
  end

  defp command(
         "register-receipt",
         %{"values" => values},
         %{assigns: %{data: %{section: :receipts, org: org, detail: %{id: receipt}}}} = socket
       ) do
    write(
      socket,
      values,
      Access.run_in_block(
        socket.assigns.actor,
        org.id,
        :member,
        :payments,
        fn _ ->
          Fiscal.register_manual(socket.assigns.actor, org.id, receipt, values["number"])
        end,
        "FOR NO KEY UPDATE"
      )
    )
  end

  defp command(
         "create-type",
         %{"values" => values},
         %{
           assigns: %{
             data: %{section: :types, org: org, branches: [first | _]} = data
           }
         } = socket
       ) do
    network = socket.assigns.live_action == :network_catalog
    branch = if network, do: nil, else: data.branch.id
    item = edited_type(data, socket.assigns.params, branch)
    kind = data[:catalog] || data[:local_kind] || values["kind"]

    with true <- kind in ["pass", "certificate"],
         true <- is_nil(socket.assigns.params["edit"]) or not is_nil(item),
         {:ok, attrs, terms} <-
           type_values(Map.put(values, "kind", kind), if(network, do: first, else: data.branch)),
         true <-
           values["service"] in [nil, ""] or
             (values["service"] == "keep" and not is_nil(item)) or
             Enum.any?(data.services, &(&1.id == id(values["service"]))) do
      terms = preserve_conditions(item, terms, values["service"])

      attrs =
        Map.merge(attrs, %{
          shared: values["shared"] == "true",
          branch_enabled: values["branch_enabled"],
          confirmation: values["confirmation"]
        })

      result =
        BenefitTypes.save(
          socket.assigns.actor,
          org.id,
          branch,
          socket.assigns.key,
          attrs,
          terms,
          [],
          item && item.id,
          if(item, do: values["revision"], else: :new)
        )

      if match?({:ok, _}, result) do
        socket
        |> put_flash(:info, gettext("Сохранено."))
        |> push_patch(to: towards(data, socket.assigns.params))
      else
        write(socket, values, result)
      end
    else
      _ -> assign(socket, draft: values, error: message(:invalid_input))
    end
  end

  defp command("retry", _, socket), do: socket
  defp command("refresh", _, socket), do: socket
  defp command(_, _, socket), do: socket

  defp edited_type(data, params, owner) do
    if data.selected && data.selected.id == id(params["edit"]) &&
         editable_type?(data.selected, data.org, owner),
       do: data.selected
  end

  defp branch_control?(row, org) do
    is_list(row.disabled_branch_ids) && Ritmica.Permissions.available?(org, :edit_branch)
  end

  defp editable_type?(row, org, owner) do
    if row.owner_branch_id,
      do: row.owner_branch_id == owner && Ritmica.Permissions.available?(org, :edit_branch),
      else:
        is_list(row.disabled_branch_ids) && Ritmica.Permissions.available?(org, :shared_benefits)
  end

  defp prepare_type_editor(
         %{
           assigns: %{
             data: %{section: :types, branches: [first | _]} = data,
             params: %{"edit" => _} = params
           }
         } = socket
       ) do
    branch = if data[:catalog], do: nil, else: data.branch.id

    case edited_type(data, params, branch) do
      nil when not is_nil(data.selected) ->
        if branch_control?(data.selected, data.org),
          do: socket,
          else: assign(socket, error: message(:not_found))

      nil ->
        assign(socket, error: message(:not_found))

      item ->
        t = item.terms

        expiry =
          if t["expires_at"] do
            {:ok, dt, _} = DateTime.from_iso8601(t["expires_at"])
            Calendar.local_date(DateTime.add(dt, -1), if(branch, do: data.branch, else: first))
          else
            t["expires_on"]
          end

        values = %{
          "revision" => Ritmica.Repo.revision(item),
          "branch_enabled" => to_string(item.branch_visible),
          "name" => item.name,
          "currency" => item.currency,
          "nominal" => decimal_minor(item.nominal_minor),
          "price" => decimal_minor(item.price_minor),
          "visits" => t["visits"],
          "service" => service_choice(t, data.services),
          "expiry" => expiry,
          "shared" => to_string(is_nil(item.owner_branch_id)),
          "partial" => if(t["partial"], do: "on"),
          "combine" => if(t["combine"], do: "on"),
          "late_restore" => if(t["late_restore"] || t["restore_late"], do: "on"),
          "no_show_restore" => if(t["no_show_restore"] || t["restore_no_show"], do: "on")
        }

        assign(socket, draft: values)
    end
  end

  defp prepare_type_editor(socket), do: socket

  # Older certificates may cover several services or carry extra redemption limits.
  defp service_choice(terms, services) do
    case terms["service_ids"] || List.wrap(terms["service_id"]) do
      [] -> ""
      [only] -> if Enum.any?(services, &(&1.id == only)), do: to_string(only), else: "keep"
      _ -> "keep"
    end
  end

  defp preserve_conditions(nil, terms, _), do: terms

  defp preserve_conditions(%{kind: :pass, terms: original}, terms, choice) do
    if choice == "keep", do: %{terms | service_id: original["service_id"]}, else: terms
  end

  defp preserve_conditions(%{kind: :certificate, terms: original}, terms, choice) do
    terms = if choice == "keep", do: %{terms | service_ids: original["service_ids"]}, else: terms

    Enum.reduce([:minimum_minor, :maximum_minor, :restore_studio, :restore_timely], terms, fn key,
                                                                                              acc ->
      case Map.fetch(original, Atom.to_string(key)) do
        {:ok, value} -> Map.put(acc, key, value)
        :error -> acc
      end
    end)
  end

  defp decimal_minor(nil), do: nil
  defp decimal_minor(value), do: Decimal.to_string(Decimal.div(value, 100), :normal)

  defp write(socket, values, {:ok, _}) do
    socket
    |> assign(
      notice: gettext("Операция сохранена."),
      error: nil,
      draft: values
    )
    |> refresh()
  end

  defp write(socket, values, {:error, {:scope_review, r}}) do
    assign(socket, draft: Map.put(values, "review", r), error: nil)
  end

  defp write(socket, values, {:error, error}),
    do: assign(socket, error: message(error), draft: values, notice: nil)

  defp policy(%{"enabled" => "on"} = v) do
    with late when is_integer(late) <- integer(v["late"]),
         no_show when is_integer(no_show) <- integer(v["no_show"]) do
      {:ok, %{late_refund_percent: late, no_show_refund_percent: no_show}}
    else
      _ -> {:error, :invalid_input}
    end
  end

  defp policy(_), do: {:ok, nil}

  defp type_values(v, branch) do
    with {:ok, date} <- parse_date(v["expiry"]),
         {:ok, price} <- optional_minor(v["price"]),
         {:ok, nominal} <- optional_minor(v["nominal"]) do
      attrs = %{
        kind: v["kind"],
        name: v["name"],
        currency: v["currency"],
        price_minor: price,
        nominal_minor: nominal
      }

      terms =
        case v["kind"] do
          "pass" ->
            %{
              visits: integer(v["visits"]),
              service_id: id(v["service"]),
              expires_at: if(date, do: elem(Calendar.bounds(date, branch), 1)),
              late_restore: v["late_restore"] in ["true", "on"],
              no_show_restore: v["no_show_restore"] in ["true", "on"]
            }

          "certificate" ->
            %{
              expires_on: date,
              partial: v["partial"] in ["true", "on"],
              combine: v["combine"] in ["true", "on"],
              service_ids: Enum.reject([id(v["service"])], &is_nil/1),
              restore_late: v["late_restore"] in ["true", "on"],
              restore_no_show: v["no_show_restore"] in ["true", "on"]
            }

          _ ->
            %{}
        end

      {:ok, attrs, terms}
    end
  end

  def parse_date(value) when value in [nil, ""], do: {:ok, nil}

  def parse_date(value) when is_binary(value) and byte_size(value) == 10 do
    case Date.from_iso8601(value) do
      {:ok, %{year: year} = date} when year in 1900..9998 -> {:ok, date}
      _ -> {:error, :invalid_date}
    end
  end

  def parse_date(_), do: {:error, :invalid_date}

  defp optional_minor(value) when value in [nil, ""], do: {:ok, nil}

  defp optional_minor(value),
    do: if(is_integer(minor(value)), do: {:ok, minor(value)}, else: {:error, :invalid_input})

  defdelegate minor(value), to: RitmicaWeb.AdminFields, as: :amount_minor

  defp integer("0"), do: 0
  defp integer(value), do: id(value)

  def status(raw, statuses \\ localized_statuses()),
    do: Enum.find_value(statuses, fn {key, _} -> if to_string(key) == raw, do: key end)

  def label(status), do: Keyword.get(localized_statuses(), status, extra_label(status))
  defp extra_label(:refund_due), do: gettext("Поздняя оплата, возврат")
  defp extra_label(:released), do: gettext("Резерв освобождён")
  defp extra_label(:reconciling), do: gettext("На сверке")
  defp extra_label(:reserved), do: gettext("Зарезервировано")
  defp extra_label(:spent), do: gettext("Списано")
  defp extra_label(:restored), do: gettext("Восстановлено")
  defp extra_label(_), do: gettext("Требуется проверка")

  def kind(:reserve), do: gettext("Предоплата")
  def kind(:link), do: gettext("Платёжная ссылка")
  def kind(:cash), do: gettext("Оплата на месте")
  def kind(:package), do: gettext("Продажа абонемента")
  def kind(:advance), do: gettext("Предоплата")
  def kind(:settlement), do: gettext("Приход")
  def kind(:charge), do: gettext("Приход")
  def kind(:refund), do: gettext("Возврат")
  def kind(:pass), do: gettext("Абонемент")
  def kind(:certificate), do: gettext("Сертификат")

  defp params_for(params),
    do:
      Map.take(
        params,
        ~w(from until all_dates status customer actor operation source after sort kind page page_ref name)
      )

  defp towards(data, params, extra \\ %{})

  defp towards(%{catalog: kind} = data, _params, extra),
    do: catalog_path(data.org.id, kind, data.branch && data.branch.id, extra)

  defp towards(data, params, extra),
    do: path(data.org.id, data.section, data.branch.id, Map.merge(params_for(params), extra))

  defp format_time(date, branch), do: RitmicaWeb.Values.local(date, branch.time_zone)

  defp ledger_amount(:cash, %{kind: :refund} = row), do: "−" <> amount(row)
  defp ledger_amount(_, row), do: amount(row)

  defp amount(%{amount_minor: amount, currency: currency}), do: booking_price(amount, currency)

  defp operation_name(value) do
    case String.split(value, ":", parts: 2) |> hd() do
      "issue" -> gettext("Выдача")
      "reserve" -> gettext("Резерв")
      "spend" -> gettext("Списание")
      "redeem" -> gettext("Зачёт")
      "restore" -> gettext("Восстановление")
      "transfer" -> gettext("Перенос")
      "correct" -> gettext("Коррекция")
      _ -> value
    end
  end

  attr(:checkout, :map, required: true)
  attr(:show_status, :boolean, default: true)

  def checkout_link(assigns) do
    ~H"""
    <div class="finance-checkout">
      <SaladUI.Badge.badge :if={@show_status} class="work-badge">{label(@checkout.status)}</SaladUI.Badge.badge>
      <a :if={@checkout.checkout_url} href={@checkout.checkout_url} target="_blank" rel="noopener noreferrer" class="work-button work-outline">{gettext("Открыть оплату")}</a>
      <SaladUI.Input.input :if={@checkout.checkout_url} id={"checkout-url-#{@checkout.payment_reference}"} type="url" readonly value={@checkout.checkout_url} aria-label={gettext("Платёжная ссылка")} />
      <SaladUI.Button.button :if={@checkout.checkout_url} type="button" data-copy-field={"checkout-url-#{@checkout.payment_reference}"} class="work-button work-outline">{gettext("Скопировать ссылку")}</SaladUI.Button.button>
      <RitmicaWeb.WorkplaceControls.toast :if={@checkout.checkout_url}><span data-copy-feedback></span></RitmicaWeb.WorkplaceControls.toast>
    </div>
    """
  end

  defp benefit_summary(assigns) do
    ~H"""
    <% product = @item[:pass] || @item.certificate %>
    <dl class="finance-summary">
      <div><dt>{gettext("Клиент")}</dt><dd>{@item.customer_name}</dd></div>
      <div><dt>{gettext("Филиал выдачи")}</dt><dd>{@branch.name}</dd></div>
      <div :if={product.actor_id}><dt>{gettext("Оформил")}</dt><dd>{@item.author || "№#{product.actor_id}"}</dd></div>
      <%= if pass = @item[:pass] do %>
        <div><dt>{gettext("Доступно посещений")}</dt><dd>{pass.available} {gettext("из")} {pass.total}</dd></div>
        <div><dt>{gettext("Действует до")}</dt><dd>{if pass.expires_at, do: Date.to_iso8601(DateTime.to_date(pass.expires_at)), else: gettext("Без срока")}</dd></div>
        <div :if={pass.service_id}><dt>{gettext("Услуга")}</dt><dd>№{pass.service_id}</dd></div>
        <div :if={pass.late_restore || pass.no_show_restore}><dt>{gettext("Восстановление посещения")}</dt><dd>{restore_terms(pass.late_restore, pass.no_show_restore)}</dd></div>
      <% else %>
        <% policy = @item.certificate.policy %>
        <div><dt>{gettext("Номинал")}</dt><dd>{booking_price(@item.certificate.nominal_minor, @item.certificate.currency)}</dd></div>
        <div><dt>{gettext("Доступно")}</dt><dd>{booking_price(@item.certificate.available_minor, @item.certificate.currency)}</dd></div>
        <div><dt>{gettext("Действует по")}</dt><dd>{policy["expires_on"] || gettext("Без срока")}</dd></div>
        <div :if={policy["service_ids"] != []}><dt>{gettext("Услуги")}</dt><dd>{Enum.join(policy["service_ids"], ", ")}</dd></div>
        <div :if={policy["partial"]}><dt>{gettext("Частичное использование")}</dt><dd>{gettext("Разрешено")}</dd></div>
        <div :if={policy["combine"]}><dt>{gettext("Доплата другим способом")}</dt><dd>{gettext("Разрешена")}</dd></div>
      <% end %>
    </dl>
    """
  end

  defp restore_terms(true, true), do: gettext("При поздней отмене и при неявке")
  defp restore_terms(true, false), do: gettext("При поздней отмене")
  defp restore_terms(false, true), do: gettext("При неявке")

  defp record_label(%{status: :succeeded, released_at: date}) when not is_nil(date),
    do: label(:refund_due)

  defp record_label(%{status: :pending, released_at: date}) when not is_nil(date),
    do: label(:released)

  defp record_label(%{status: status}), do: label(status)

  defp sheet_focus(%{"return_cash" => "1", "cash_entry" => value}),
    do: "finance-row-#{value}"

  defp sheet_focus(%{"edit" => id}), do: "finance-edit-type-#{id}"
  defp sheet_focus(%{"detail" => value}), do: "finance-row-#{value}"
  defp sheet_focus(%{"new" => kind}) when kind in ["pass", "certificate"], do: "finance-open-type"
  defp sheet_focus(%{"new" => mode}), do: "finance-open-#{mode}"

  defp sheet_title(:types, %{"edit" => _, "kind" => "certificate"}),
    do: gettext("Настройки сертификата")

  defp sheet_title(:types, %{"edit" => _, "kind" => "pass"}), do: gettext("Настройки абонемента")
  defp sheet_title(:types, %{"edit" => _}), do: gettext("Настройки")
  defp sheet_title(:checkout, _), do: gettext("Обязательная предоплата")
  defp sheet_title(:types, %{"kind" => "certificate"}), do: gettext("Создать сертификат")
  defp sheet_title(:types, %{"kind" => "pass"}), do: gettext("Создать абонемент")
  defp sheet_title(:types, _), do: gettext("Новый вид")
  defp sheet_title(_, %{"new" => "issue"}), do: gettext("Выдать клиенту")
  defp sheet_title(:certificates, %{"new" => "sell"}), do: gettext("Продать сертификат")
  defp sheet_title(_, %{"new" => "sell"}), do: gettext("Продать абонемент")

  defp sheet_title(:payments, params),
    do: gettext("Платёж №%{id}", id: params["detail"])

  defp sheet_title(:receipts, params),
    do: gettext("Чек №%{id}", id: params["detail"])

  defp sheet_title(:passes, params),
    do: gettext("Абонемент №%{id}", id: params["detail"])

  defp sheet_title(:certificates, params),
    do: gettext("Сертификат №%{id}", id: params["detail"])

  defp sheet_title(_, _), do: gettext("Операция")

  defp type_orders(product) do
    by_amount =
      if product == "certificate",
        do: [
          {gettext("Сначала меньший номинал"), "lowest"},
          {gettext("Сначала больший номинал"), "highest"}
        ],
        else: [{gettext("Сначала дешевле"), "lowest"}, {gettext("Сначала дороже"), "highest"}]

    [{gettext("По названию А–Я"), ""}, {gettext("По названию Я–А"), "reverse"}] ++
      by_amount ++ if(product, do: [], else: [{gettext("По типу"), "kind"}])
  end

  defp benefit_amount(%{kind: :certificate} = row), do: type_summary(row)
  defp benefit_amount(%{price_minor: nil}), do: "—"
  defp benefit_amount(row), do: booking_price(row.price_minor, row.currency)

  def type_summary(%{kind: :pass} = row) do
    price =
      if row.price_minor, do: " " <> booking_price(row.price_minor, row.currency), else: ""

    gettext("%{visits} посещений", visits: row.terms["visits"]) <> price
  end

  def type_summary(row), do: booking_price(row.nominal_minor, row.currency)

  defp payment_service_path(org, %{owner_branch_id: nil, id: id}),
    do: RitmicaWeb.NetworkWorkspace.path(org, :services, nil, %{"service" => id})

  defp payment_service_path(org, service),
    do:
      RitmicaWeb.StudioLive.path(org, :services, service.owner_branch_id, %{
        "service" => service.id
      })

  def message(:service_scope),
    do: gettext("Проверьте область услуги. Для общего типа сначала сделайте услугу общей.")

  def message(:dependent_services),
    do: gettext("Сначала отвяжите тип от общих услуг и услуг других филиалов.")

  def message(:block_disabled), do: gettext("Модуль отключён для организации.")
  def message(:forbidden), do: gettext("Нет доступа к этому разделу.")
  def message(:not_found), do: gettext("Объект недоступен в выбранном филиале.")
  def message(:invalid_filters), do: gettext("Проверьте даты и фильтры.")

  def message(:online_payment_required),
    do: gettext("Для предоплаты разрешите оплату онлайн в настройках услуги.")

  def message(:inactive_store), do: gettext("Выберите действующий магазин.")

  def message(:provider_not_configured),
    do: gettext("Настройка подключения отсутствует в защищённом хранилище.")

  def message(:amount_exceeds_balance), do: gettext("Сумма превышает доступный остаток.")
  def message(:payment_pending), do: gettext("Платёж ещё не подтверждён.")
  def message(:payment_exists), do: gettext("По визиту уже есть платёж.")

  def message(:certificate_unavailable),
    do: gettext("Сертификат не подходит по условиям или остатку.")

  def message(:invalid_renewal),
    do: gettext("Этот абонемент недоступен для продления. Обновите выбор.")

  def message(:pass_unavailable), do: gettext("Абонемент не подходит по условиям или остатку.")

  def message(:invalid_booking_state),
    do: gettext("Текущее состояние визита не допускает действие.")

  def message(:sale_unavailable), do: gettext("Для выбранного вида продажа по ссылке недоступна.")

  def message(:idempotency_conflict),
    do: gettext("Команда с этим номером уже выполнена. Откройте актуальные данные.")

  def message(_), do: gettext("Проверьте введённые данные и допустимость операции.")
end
