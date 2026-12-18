defmodule RitmicaWeb.FinanceLive do
  @moduledoc false
  import RitmicaWeb.FinanceLive.SectionData
  import RitmicaWeb.FinanceLive.BenefitForm
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, booking_price: 2]

  alias Ritmica.BenefitTypes
  alias Ritmica.Payments
  alias RitmicaWeb.FinanceLive.{Issue, RefundForm, TransactionForm}

  defdelegate parse_date(value), to: RitmicaWeb.FinanceLive.BenefitForm, as: :parse_form_date
  def finance_sections(org), do: read_finance_sections(org)
  def benefit_sections(org), do: read_benefit_sections(org)

  def path(org, section, branch, params \\ %{}) do
    finance_path(org, section, branch, params)
  end

  def catalog_path(org, kind, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    "/panel/companies/#{org}/network/loyalty/#{kind}" <>
      if(map_size(query) == 0, do: "", else: "?" <> URI.encode_query(query))
  end

  defp finance_path(org, section, branch, params) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    "/panel/companies/#{org}/finance/#{section}" <>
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
     |> prepare_type_editor(message(:not_found))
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
      TransactionForm.filters(values)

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
         {:ok, terms} <- TransactionForm.policy(values) do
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
      Payments.register_receipt(socket.assigns.actor, org.id, receipt, values["number"])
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

  defdelegate minor(value), to: RitmicaWeb.AdminFields, as: :amount_minor

  def status(raw, statuses \\ localized_statuses()),
    do: parse_status(raw, statuses)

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
      <div><dt>{gettext("Локация выдачи")}</dt><dd>{@branch.name}</dd></div>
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
    do: gettext("Сначала отвяжите тип от общих услуг и услуг других локаций.")

  def message(:block_disabled), do: gettext("Модуль отключён для компании.")
  def message(:forbidden), do: gettext("Нет доступа к этому разделу.")
  def message(:not_found), do: gettext("Объект недоступен в выбранной локации.")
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
