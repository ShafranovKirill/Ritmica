defmodule RitmicaWeb.FinanceLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, booking_price: 2]

  alias Ritmica.{Access, BenefitTypes, Catalog, Certificates, Customers, Organizations, Passes}
  alias Ritmica.{Payments, Registries, Workplace}
  alias RitmicaWeb.FinanceLive.{Issue, Ledger, RefundForm}
  alias Ritmica.Payments.Fiscal
  alias Ritmica.Scheduling.Calendar

  @finance [
    payments: "Финансовые операции",
    cash: "Счета и кассы",
    receipts: "Чеки",
    checkout: "Приём оплаты"
  ]
  @benefits [types: "Виды", passes: "Выданные абонементы", certificates: "Выданные сертификаты"]
  @statuses [
    pending: "Ожидает подтверждения",
    succeeded: "Подтверждено",
    canceled: "Отменено",
    review: "На сверке"
  ]

  @benefit_statuses [available: "Действует", depleted: "Исчерпан", expired: "Истёк"]

  def finance_sections(org) do
    if manager?(org) and :payments in org.enabled_blocks do
      Enum.reject(@finance, fn {key, _} -> key == :checkout and org.role != :owner end)
    else
      []
    end
  end

  def benefit_sections(org) do
    if manager?(org) and :passes_and_gift_cards in org.enabled_blocks, do: @benefits, else: []
  end

  defp manager?(org), do: org.role in [:owner, :admin]

  def path(org, section, branch, params \\ %{}) do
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
       statuses: @statuses,
       benefit_statuses: @benefit_statuses
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    params = Map.filter(params, fn {_, value} -> is_binary(value) end)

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
     |> refresh()}
  end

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
      assign(socket, data: nil, load_error: "Ошибка загрузки. Повторите запрос.")
  end

  defp load(%{actor: actor, params: params} = a) do
    org_id = id(params["org"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         {section, title} <-
           Enum.find(
             finance_sections(org) ++ benefit_sections(org),
             fn {section, _} -> to_string(section) == params["section"] end
           ),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         %{} = branch <- select_branch(branches, params["branch"]),
         {:ok, content} <- load_section(section, org, branch, a) do
      {:ok,
       Map.merge(content, %{
         org: org,
         branch: branch,
         branches: branches,
         title: title,
         section: section
       })}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp select_branch(branches, nil), do: List.first(branches)
  defp select_branch(branches, raw), do: Enum.find(branches, &(&1.id == id(raw)))

  defp load_section(:checkout, org, _, a), do: Payments.checkout_settings(a.actor, org.id)

  defp load_section(:types, org, branch, a) do
    with {:ok, types} <- BenefitTypes.list(a.actor, org.id),
         {:ok, services} <- Catalog.branch_services(a.actor, org.id, branch.id) do
      {:ok, %{rows: types, services: services}}
    end
  end

  defp load_section(section, org, branch, a) when section in [:cash, :payments, :receipts] do
    case Ledger.load(section, org, branch, a.actor, a.params) do
      {:error, {:invalid_period, field, message}} ->
        {:ok, %{rows: [], period_errors: %{field => message}}}

      result ->
        result
    end
  end

  defp load_section(section, org, branch, a) when section in [:passes, :certificates] do
    opts = %{
      branch_id: branch.id,
      after_id: id(a.params["after"]) || 0,
      customer_id: id(a.params["customer"]),
      status: status(a.params["status"], @benefit_statuses)
    }

    with {:ok, page} <- Registries.list(a.actor, org.id, section, opts),
         {:ok, types} <- BenefitTypes.list(a.actor, org.id),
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

  defp command("filters", values, %{assigns: %{data: data}} = socket) do
    params =
      values
      |> Map.take(~w(from until status customer source))
      |> Map.reject(fn {_, v} -> v == "" end)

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
         %{assigns: %{data: %{section: :types, org: org, branch: branch}}} = socket
       ) do
    with {:ok, attrs, terms} <- type_values(values, branch) do
      write(
        socket,
        values,
        BenefitTypes.create(socket.assigns.actor, org.id, socket.assigns.key, attrs, terms)
      )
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
      notice: "Операция сохранена.",
      error: nil,
      draft: values
    )
    |> refresh()
  end

  defp write(socket, values, {:error, error}),
    do: assign(socket, error: message(error), draft: values, notice: nil)

  defp policy(%{"enabled" => "on"} = v) do
    with store when is_integer(store) <- id(v["store"]),
         late when is_integer(late) <- integer(v["late"]),
         no_show when is_integer(no_show) <- integer(v["no_show"]) do
      {:ok, %{store_id: store, late_refund_percent: late, no_show_refund_percent: no_show}}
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

  def status(raw, statuses \\ @statuses),
    do: Enum.find_value(statuses, fn {key, _} -> if to_string(key) == raw, do: key end)

  def label(status), do: Keyword.get(@statuses, status, extra_label(status))
  defp extra_label(:refund_due), do: "Поздняя оплата · возврат"
  defp extra_label(:released), do: "Резерв освобождён"
  defp extra_label(:reconciling), do: "На сверке"
  defp extra_label(:reserved), do: "Зарезервировано"
  defp extra_label(:spent), do: "Списано"
  defp extra_label(:restored), do: "Восстановлено"
  defp extra_label(_), do: "Требуется проверка"

  def kind(:reserve), do: "Предоплата"
  def kind(:link), do: "Платёжная ссылка"
  def kind(:cash), do: "Оплата на месте"
  def kind(:package), do: "Продажа абонемента"
  def kind(:advance), do: "Предоплата"
  def kind(:settlement), do: "Приход"
  def kind(:charge), do: "Приход"
  def kind(:refund), do: "Возврат"
  def kind(:pass), do: "Абонемент"
  def kind(:certificate), do: "Сертификат"

  defp params_for(params), do: Map.take(params, ~w(from until status customer source after))

  defp towards(data, params, extra \\ %{}),
    do: path(data.org.id, data.section, data.branch.id, Map.merge(params_for(params), extra))

  defp format_time(date, branch),
    do:
      date |> DateTime.shift_zone!(branch.time_zone) |> Elixir.Calendar.strftime("%d.%m.%Y %H:%M")

  defp ledger_amount(:cash, %{kind: :refund} = row), do: "−" <> amount(row)
  defp ledger_amount(_, row), do: amount(row)

  defp amount(%{amount_minor: amount, currency: currency}), do: booking_price(amount, currency)

  defp operation_name(value) do
    case String.split(value, ":", parts: 2) |> hd() do
      "issue" -> "Выдача"
      "reserve" -> "Резерв"
      "spend" -> "Списание"
      "redeem" -> "Зачёт"
      "restore" -> "Восстановление"
      "transfer" -> "Перенос"
      "correct" -> "Коррекция"
      _ -> value
    end
  end

  attr(:checkout, :map, required: true)
  attr(:show_status, :boolean, default: true)

  def checkout_link(assigns) do
    ~H"""
    <div class="finance-checkout">
      <SaladUI.Badge.badge :if={@show_status} class="work-badge">{label(@checkout.status)}</SaladUI.Badge.badge>
      <a :if={@checkout.checkout_url} href={@checkout.checkout_url} target="_blank" rel="noopener noreferrer" class="work-inline-link">Открыть оплату</a>
      <input :if={@checkout.checkout_url} id={"checkout-url-#{@checkout.payment_reference}"} type="url" readonly value={@checkout.checkout_url} aria-label="Платёжная ссылка" />
      <button :if={@checkout.checkout_url} type="button" data-copy-field={"checkout-url-#{@checkout.payment_reference}"} class="work-button work-outline">Скопировать ссылку</button>
      <span :if={@checkout.checkout_url} data-copy-feedback role="status"></span>
    </div>
    """
  end

  defp benefit_summary(assigns) do
    ~H"""
    <dl class="finance-summary">
      <div><dt>Клиент</dt><dd>№{(@item[:pass] || @item.certificate).customer_id}</dd></div>
      <%= if pass = @item[:pass] do %>
        <div><dt>Доступно посещений</dt><dd>{pass.available} из {pass.total}</dd></div>
        <div><dt>Действует до</dt><dd>{if pass.expires_at, do: Date.to_iso8601(DateTime.to_date(pass.expires_at)), else: "Без срока"}</dd></div>
      <% else %>
        <div><dt>Номинал</dt><dd>{booking_price(@item.certificate.nominal_minor, @item.certificate.currency)}</dd></div>
        <div><dt>Доступно</dt><dd>{booking_price(@item.certificate.available_minor, @item.certificate.currency)}</dd></div>
        <div><dt>Действует по</dt><dd>{@item.certificate.policy["expires_on"] || "Без срока"}</dd></div>
      <% end %>
    </dl>
    """
  end

  defp record_label(%{status: :succeeded, released_at: date}) when not is_nil(date),
    do: label(:refund_due)

  defp record_label(%{status: :pending, released_at: date}) when not is_nil(date),
    do: label(:released)

  defp record_label(%{status: status}), do: label(status)

  defp sheet_focus(%{"return_cash" => "1", "cash_entry" => value}),
    do: "finance-row-#{value}"

  defp sheet_focus(%{"detail" => value}), do: "finance-row-#{value}"
  defp sheet_focus(%{"new" => "pass"}), do: "finance-open-type"
  defp sheet_focus(%{"new" => mode}), do: "finance-open-#{mode}"

  defp sheet_title(:checkout, _), do: "Обязательная предоплата"
  defp sheet_title(:types, _), do: "Новый вид"
  defp sheet_title(_, %{"new" => "issue"}), do: "Выдать клиенту"
  defp sheet_title(_, %{"new" => "sell"}), do: "Продать абонемент"
  defp sheet_title(:payments, params), do: "Платёж №#{params["detail"]}"
  defp sheet_title(:receipts, params), do: "Чек №#{params["detail"]}"
  defp sheet_title(:passes, params), do: "Абонемент №#{params["detail"]}"
  defp sheet_title(:certificates, params), do: "Сертификат №#{params["detail"]}"
  defp sheet_title(_, _), do: "Операция"

  def type_summary(%{kind: :pass} = row) do
    price =
      if row.price_minor, do: " · " <> booking_price(row.price_minor, row.currency), else: ""

    "#{row.terms["visits"]} посещений" <> price
  end

  def type_summary(row), do: booking_price(row.nominal_minor, row.currency)

  defp signed_amount(value, currency) do
    prefix = if value < 0, do: "−", else: "+"
    prefix <> booking_price(abs(value), currency)
  end

  def message(:block_disabled), do: "Модуль отключён для организации."
  def message(:forbidden), do: "Нет доступа к этому разделу."
  def message(:not_found), do: "Объект недоступен в выбранном филиале."
  def message(:invalid_filters), do: "Проверьте даты и фильтры."
  def message(:inactive_store), do: "Выберите действующий магазин."

  def message(:provider_not_configured),
    do: "Настройка подключения отсутствует в защищённом хранилище."

  def message(:amount_exceeds_balance), do: "Сумма превышает доступный остаток."
  def message(:payment_pending), do: "Платёж ещё не подтверждён."
  def message(:payment_exists), do: "По визиту уже есть платёж."
  def message(:certificate_unavailable), do: "Сертификат не подходит по условиям или остатку."
  def message(:invalid_renewal), do: "Этот абонемент недоступен для продления. Обновите выбор."
  def message(:pass_unavailable), do: "Абонемент не подходит по условиям или остатку."
  def message(:invalid_booking_state), do: "Текущее состояние визита не допускает действие."
  def message(:sale_unavailable), do: "Для выбранного вида продажа по ссылке недоступна."

  def message(:idempotency_conflict),
    do: "Команда с этим номером уже выполнена. Откройте актуальные данные."

  def message(_), do: "Проверьте введённые данные и допустимость операции."
end
