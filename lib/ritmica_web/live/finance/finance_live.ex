defmodule RitmicaWeb.FinanceLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, booking_price: 2]

  alias Ritmica.{Access, BenefitTypes, Catalog, Certificates, Customers, Organizations, Passes}
  alias Ritmica.{Payments, Registries, Workplace}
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
  def handle_params(params, _, socket) do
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
       notice: nil,
       draft: %{},
       search: "",
       key: action_key(params)
     )
     |> refresh()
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
  def handle_info(:workplace_access_changed, socket) do
    {:noreply, socket |> assign(draft: %{}, search: "") |> refresh()}
  end

  def handle_info(:finance_record_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)
    {:noreply, if(socket.assigns.data, do: command(event, params, socket), else: socket)}
  end

  defp refresh(socket) do
    %{actor: actor, work_token: token} = a = socket.assigns

    case Workplace.authenticate(token, "staff") do
      {:ok, %{account_id: ^actor}} ->
        case load(a) do
          {:ok, data} -> assign(socket, data: data, load_error: nil)
          {:error, error} -> assign(socket, data: nil, load_error: message(error))
        end

      _ ->
        socket
        |> assign(data: nil)
        |> redirect(to: "/admin/sign-in")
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

  defp load_section(:types, org, _, %{live_action: :network_catalog} = a) do
    with {:ok, types} <- BenefitTypes.list(a.actor, org.id),
         {:ok, services} <- Catalog.benefit_service_options(a.actor, org.id) do
      {:ok,
       %{
         rows: Enum.filter(types, &(to_string(&1.kind) == a.params["kind"])),
         services: services,
         catalog: a.params["kind"]
       }}
    end
  end

  defp load_section(:types, org, branch, a) do
    with {:ok, types} <- BenefitTypes.list(a.actor, org.id, branch.id, :manage),
         {:ok, services} <- Catalog.branch_services(a.actor, org.id, branch.id) do
      kind = a.params["kind"] || a.params["new"]

      rows =
        if kind in ["pass", "certificate"],
          do: Enum.filter(types, &(to_string(&1.kind) == kind)),
          else: types

      {:ok, %{rows: rows, services: services, local_kind: kind}}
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
    opts = %{
      branch_id: branch.id,
      direction: if(a.params["sort"] == "newest", do: :desc, else: :asc),
      after_id: id(a.params["after"]) || 0,
      customer_id: id(a.params["customer"]),
      status: status(a.params["status"], localized_benefit_statuses())
    }

    with {:ok, page} <- Registries.list(a.actor, org.id, section, opts),
         {:ok, types} <- BenefitTypes.list(a.actor, org.id, branch.id),
         {:ok, people} <- Customers.search(a.actor, org.id, branch.id, {:name, a.search}, 30) do
      stores =
        case Payments.stores(a.actor, org.id, :staff) do
          {:ok, stores} -> Enum.filter(stores, & &1.active)
          _ -> []
        end

      {:ok,
       Map.merge(page, %{
         types: types,
         stores: stores,
         people:
           Issue.selected_customer(
             people.rows,
             a.actor,
             org.id,
             branch.id,
             id(a.params["customer"])
           ),
         detail: detail(a.actor, org.id, branch.id, section, a.params["detail"])
       })}
    end
  end

  defp detail(_, _, _, _, nil), do: nil

  defp detail(actor, org, branch, section, raw) do
    with record when is_integer(record) <- id(raw),
         {:ok, %{rows: [_]}} <-
           Registries.list(actor, org, section, %{branch_id: branch, id: record}) do
      case section do
        :passes -> history(Passes.history(actor, org, record))
        :certificates -> history(Certificates.history(actor, org, record))
      end
    else
      _ -> :missing
    end
  end

  defp history({:ok, item}), do: item
  defp history(_), do: :missing

  defp command(
         "type-visibility",
         %{"id" => i, "visible" => v},
         %{assigns: %{actor: actor, data: %{section: :types, branch: %{id: b}} = d}} = socket
       )
       when v in ["true", "false"] do
    case Ritmica.LoyaltyScope.visibility(
           actor,
           d.org.id,
           b,
           BenefitTypes.Type,
           id(i),
           v == "true"
         ) do
      {:ok, _} -> refresh(socket)
      {:error, e} -> assign(socket, error: message(e))
    end
  end

  defp command("filters", values, %{assigns: %{data: data, live_action: :finance}} = socket) do
    params =
      values
      |> Map.take(~w(from until status customer actor operation source sort))
      |> Map.reject(fn {_, v} -> v == "" end)
      |> RitmicaWeb.PeriodFilters.preserve_clear(values, "from", "until")

    push_patch(socket, to: path(data.org.id, data.section, data.branch.id, params))
  end

  defp command("search", %{"q" => query}, socket)
       when is_binary(query) and byte_size(query) <= 640,
       do: socket |> assign(search: query) |> refresh()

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
           is_nil(id(values["service"])) or
             Enum.any?(data.services, &(&1.id == id(values["service"]))) do
      attrs =
        Map.merge(attrs, %{
          shared: values["shared"] == "true",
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
    Enum.find(data.rows, &(&1.id == id(params["edit"]) && editable_type?(&1, data.org, owner)))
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
          "name" => item.name,
          "currency" => item.currency,
          "nominal" => decimal_minor(item.nominal_minor),
          "price" => decimal_minor(item.price_minor),
          "visits" => t["visits"],
          "service" => t["service_id"] || List.first(t["service_ids"] || []),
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
              late_restore: v["late_restore"] == "on",
              no_show_restore: v["no_show_restore"] == "on"
            }

          "certificate" ->
            %{
              expires_on: date,
              partial: v["partial"] == "on",
              combine: v["combine"] == "on",
              service_ids: Enum.reject([id(v["service"])], &is_nil/1),
              restore_late: v["late_restore"] == "on",
              restore_no_show: v["no_show_restore"] == "on"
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

  defp cash_filter_label("source", "cash"), do: gettext("Касса")
  defp cash_filter_label("source", "online"), do: gettext("Онлайн")
  defp cash_filter_label("operation", "refund"), do: gettext("Возврат")
  defp cash_filter_label("operation", "charge"), do: gettext("Приход")
  defp cash_filter_label("status", value), do: label(status(value))
  defp cash_filter_label(_, value), do: value

  defp params_for(params),
    do:
      Map.take(
        params,
        ~w(from until all_dates status customer actor operation source after sort kind)
      )

  defp towards(data, params, extra \\ %{})

  defp towards(%{catalog: kind} = data, _params, extra),
    do: catalog_path(data.org.id, kind, data.branch && data.branch.id, extra)

  defp towards(data, params, extra),
    do: path(data.org.id, data.section, data.branch.id, Map.merge(params_for(params), extra))

  defp format_time(date, branch),
    do:
      date |> DateTime.shift_zone!(branch.time_zone) |> Elixir.Calendar.strftime("%d.%m.%Y %H:%M")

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
      <div><dt>{gettext("Клиент")}</dt><dd>№{product.customer_id}</dd></div>
      <div><dt>{gettext("Филиал выдачи и использования")}</dt><dd>№{@item.selling_branch_id}</dd></div>
      <div :if={product.actor_id}><dt>{gettext("Оформил")}</dt><dd>№{product.actor_id}</dd></div>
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

  defp sheet_title(:types, %{"edit" => _}), do: gettext("Изменить условия")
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

  def type_summary(%{kind: :pass} = row) do
    price =
      if row.price_minor, do: " " <> booking_price(row.price_minor, row.currency), else: ""

    gettext("%{visits} посещений", visits: row.terms["visits"]) <> price
  end

  def type_summary(row), do: booking_price(row.nominal_minor, row.currency)

  defp signed_amount(value, currency) do
    prefix = if value < 0, do: "−", else: "+"
    prefix <> booking_price(abs(value), currency)
  end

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
