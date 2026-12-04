defmodule RitmicaWeb.FinanceLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, booking_price: 2]

  alias Ritmica.{Access, BenefitTypes, Catalog, Certificates, Customers, Organizations, Passes}
  alias Ritmica.{Payments, Registries, Workplace}
  alias Ritmica.Payments.{Fiscal, Refunds}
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
       result: nil,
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
       result: nil,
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
    {:noreply, socket |> assign(draft: %{}, search: "", result: nil) |> refresh()}
  end

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)
    {:noreply, if(socket.assigns.data, do: command(event, params, socket), else: socket)}
  end

  defp refresh(socket) do
    %{actor: actor, purpose: purpose, work_token: token} = a = socket.assigns

    case Workplace.authenticate(token, purpose) do
      {:ok, %{account_id: ^actor}} ->
        case load(a) do
          {:ok, data} -> assign(socket, data: data, load_error: nil)
          {:error, error} -> assign(socket, data: nil, load_error: message(error), result: nil)
        end

      _ ->
        socket
        |> assign(data: nil, result: nil)
        |> redirect(to: "/#{if purpose == "staff", do: "admin", else: "operator"}/sign-in")
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, load_error: "Ошибка загрузки. Повторите запрос.", result: nil)
  end

  defp load(%{actor: actor, purpose: "operator", params: %{"org" => raw}}) do
    with org when not is_nil(org) <- id(raw),
         {:ok, organization} <- Organizations.get_for_operator(actor, org),
         {:ok, stores} <- Payments.stores(actor, org, :operator) do
      {:ok,
       %{
         org: organization,
         stores: stores,
         title: "Платёжные магазины",
         branch: nil,
         branches: [],
         section: :stores
       }}
    else
      nil -> {:error, :not_found}
      error -> error
    end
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

  defp load_section(:cash, org, branch, a) do
    with {:ok, period} <- period(a.params, branch),
         {:ok, page} <-
           Payments.journal(
             a.actor,
             org.id,
             branch.id,
             Map.merge(period, %{
               after_id: id(a.params["after"]) || 0,
               source: %{"cash" => :cash, "online" => :online}[a.params["source"]]
             })
           ) do
      {:ok, page}
    end
  end

  defp load_section(section, org, branch, a) when section in [:payments, :receipts] do
    with {:ok, period} <- period(a.params, branch) do
      opts =
        Map.merge(period, %{
          branch_id: branch.id,
          after_id: id(a.params["after"]) || 0,
          status: status(a.params["status"])
        })

      with {:ok, page} <- Registries.list(a.actor, org.id, section, opts) do
        {:ok,
         Map.put(page, :detail, detail(a.actor, org.id, branch.id, section, a.params["detail"]))}
      end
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
           selected_customer(
             people.rows,
             a.actor,
             org.id,
             branch.id,
             id(a.params["customer"]) || id(a.draft["customer"])
           ),
         detail: detail(a.actor, org.id, branch.id, section, a.params["detail"])
       })}
    end
  end

  defp selected_customer(people, _, _, _, nil), do: people

  defp selected_customer(people, actor, org, branch, customer) do
    with false <- Enum.any?(people, &(&1.id == customer)),
         {:ok, %{branch_id: ^branch} = person} <- Customers.get(actor, org, customer) do
      [person | people]
    else
      _ -> people
    end
  end

  defp detail(_, _, _, _, nil), do: nil

  defp detail(actor, org, branch, :payments, raw) do
    case Payments.operation_details(actor, org, branch, id(raw)) do
      {:ok, data} -> data
      _ -> :missing
    end
  end

  defp detail(actor, org, branch, section, raw) do
    with record when is_integer(record) <- id(raw),
         {:ok, %{rows: [row]}} <-
           Registries.list(actor, org, section, %{branch_id: branch, id: record}) do
      case section do
        :receipts -> row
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
         "register-store",
         %{"values" => values},
         %{assigns: %{data: %{section: :stores, org: org}}} = socket
       ) do
    receipt =
      if values["fiscal"] == "provider",
        do: %{"mode" => "provider", "vat_code" => integer(values["vat"])},
        else: %{"mode" => "manual"}

    attrs = %{
      provider: values["provider"],
      account_ref: values["account_ref"],
      secret_ref: values["secret_ref"],
      mode: values["mode"],
      receipt_settings: receipt
    }

    write(
      socket,
      Map.delete(values, "secret_ref"),
      Payments.register_store(socket.assigns.actor, org.id, attrs)
    )
  end

  defp command(
         "activate-store",
         %{"id" => raw, "active" => value},
         %{assigns: %{data: %{section: :stores, org: org, stores: stores}}} = socket
       )
       when value in ["true", "false"] do
    case Enum.find(stores, &(&1.id == id(raw))) do
      nil ->
        assign(socket, error: message(:not_found))

      store ->
        write(
          socket,
          %{},
          Payments.set_store_active(socket.assigns.actor, org.id, store.id, value == "true")
        )
    end
  end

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
         "refund",
         %{"values" => values},
         %{assigns: %{data: %{section: :payments, org: org, detail: %{entries: entries}}}} =
           socket
       ) do
    with booking when is_integer(booking) <- id(values["booking"]),
         true <- Enum.any?(entries, &(&1.share.booking_id == booking and &1.share.active)),
         amount when is_integer(amount) <- minor(values["amount"]) do
      write(
        socket,
        values,
        Access.run_in_block(
          socket.assigns.actor,
          org.id,
          :member,
          :payments,
          fn _ ->
            Refunds.decide(
              socket.assigns.actor,
              org.id,
              "#{socket.assigns.key}:#{booking}",
              booking,
              amount,
              values["reason"]
            )
          end,
          "FOR NO KEY UPDATE"
        )
      )
    else
      _ -> assign(socket, draft: values, error: message(:invalid_input))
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

  defp command(
         "issue",
         %{"values" => values},
         %{assigns: %{params: params, data: %{section: section, org: org, branch: branch}}} =
           socket
       )
       when section in [:passes, :certificates] do
    store = if params["new"] == "sell", do: id(values["store"])

    with type when is_integer(type) <- id(values["type"]),
         customer when is_integer(customer) <- id(values["customer"]),
         true <- params["new"] in ["issue", "sell"],
         true <- params["new"] != "sell" or is_integer(store) do
      result =
        BenefitTypes.issue(
          socket.assigns.actor,
          org.id,
          branch.id,
          socket.assigns.key,
          type,
          customer,
          store
        )

      write(socket, values, result)
    else
      _ -> assign(socket, draft: values, error: message(:invalid_input))
    end
  end

  defp command("retry", _, socket), do: socket
  defp command("refresh", _, socket), do: socket
  defp command(_, _, socket), do: socket

  defp write(socket, values, {:ok, result}) do
    socket
    |> assign(
      notice: "Операция сохранена.",
      error: nil,
      draft: values,
      result: if(is_map(result) and Map.has_key?(result, :payment_reference), do: result)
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

  defp period(params, branch) do
    with {:ok, from} <- parse_date(params["from"]),
         {:ok, until} <- parse_date(params["until"]),
         true <- is_nil(from) or is_nil(until) or Date.compare(from, until) != :gt do
      {:ok,
       %{
         from: if(from, do: elem(Calendar.bounds(from, branch), 0)),
         until: if(until, do: elem(Calendar.bounds(until, branch), 1))
       }}
    else
      _ -> {:error, :invalid_filters}
    end
  end

  defp parse_date(value) when value in [nil, ""], do: {:ok, nil}

  defp parse_date(value) when is_binary(value) and byte_size(value) == 10 do
    case Date.from_iso8601(value) do
      {:ok, %{year: year} = date} when year in 1900..9998 -> {:ok, date}
      _ -> {:error, :invalid_date}
    end
  end

  defp parse_date(_), do: {:error, :invalid_date}

  defp optional_minor(value) when value in [nil, ""], do: {:ok, nil}

  defp optional_minor(value),
    do: if(is_integer(minor(value)), do: {:ok, minor(value)}, else: {:error, :invalid_input})

  defdelegate minor(value), to: RitmicaWeb.AdminFields, as: :amount_minor

  defp integer("0"), do: 0
  defp integer(value), do: id(value)

  defp status(raw, statuses \\ @statuses),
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

  defp amount(%{amount_minor: amount, currency: currency}), do: booking_price(amount, currency)

  defp sale_types(data, mode) do
    Enum.filter(data.types, fn t ->
      ((data.section == :passes and t.kind == :pass) or
         (data.section == :certificates and t.kind == :certificate)) and
        (mode != "sell" or (t.kind == :pass and t.currency == "RUB" and is_integer(t.price_minor)))
    end)
  end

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

  defp type_summary(%{kind: :pass} = row) do
    price =
      if row.price_minor, do: " · " <> booking_price(row.price_minor, row.currency), else: ""

    "#{row.terms["visits"]} посещений" <> price
  end

  defp type_summary(row), do: booking_price(row.nominal_minor, row.currency)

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
  def message(:pass_unavailable), do: "Абонемент не подходит по условиям или остатку."
  def message(:invalid_booking_state), do: "Текущее состояние визита не допускает действие."
  def message(:sale_unavailable), do: "Для выбранного вида продажа по ссылке недоступна."

  def message(:idempotency_conflict),
    do: "Команда с этим номером уже выполнена. Откройте актуальные данные."

  def message(_), do: "Проверьте введённые данные и допустимость операции."
end
