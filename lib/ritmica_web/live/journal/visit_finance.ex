defmodule RitmicaWeb.VisitFinance do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, booking_price: 2]
  alias Ritmica.{Access, Certificates, Organizations, Passes, Payments}
  alias RitmicaWeb.FinanceLive

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket, data: nil, draft: %{}, error: nil, notice: nil, key: Ecto.UUID.generate())}
  end

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> refresh()}

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)
    socket = if socket.assigns.data, do: command(event, params, socket), else: socket

    if event in ["cash", "link", "apply-pass", "apply-certificate"] && socket.assigns.data do
      id = "visit-finance-" <> String.replace_prefix(event, "apply-", "")
      outcome = if socket.assigns.error, do: "editor:invalid", else: "editor:saved"
      {:noreply, push_event(socket, outcome, %{id: id})}
    else
      {:noreply, socket}
    end
  end

  defp refresh(socket) do
    %{actor: actor, org: org, visit: visit, work_token: token} = socket.assigns

    with {:ok, _} <- RitmicaWeb.WorkplaceAuth.current(token, "staff", actor),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{role: role, enabled_blocks: blocks} = member when role in [:owner, :admin] <-
           Enum.find(orgs, &(&1.id == org)),
         true <- :payments in blocks or :passes_and_gift_cards in blocks,
         {:ok, finance} <- Payments.visit_finance(actor, org, visit) do
      money = :payments in blocks
      benefits = :passes_and_gift_cards in blocks
      stores = if money, do: active_stores(actor, org), else: []
      candidates = if benefits, do: Payments.visit_benefits(actor, org, visit), else: {[], []}
      {passes, cards} = candidates

      assign(socket,
        data:
          Map.merge(finance, %{
            money: money,
            benefits: benefits,
            stores: stores,
            passes: passes,
            cards: cards,
            refunds: money and (role == :owner or member.refund_payments)
          })
      )
    else
      _ -> assign(socket, data: nil, draft: %{}, notice: nil)
    end
  end

  defp active_stores(actor, org) do
    case Payments.stores(actor, org, :staff) do
      {:ok, stores} -> Enum.filter(stores, & &1.active)
      _ -> []
    end
  end

  defp command("cash", values, %{assigns: %{data: %{money: true}}} = socket) do
    %{actor: actor, org: org, key: key, visit: visit} = socket.assigns

    result =
      in_block(socket, :payments, fn -> Payments.charge(actor, org, key, [visit], :cash) end)

    finish(socket, values, result)
  end

  defp command("link", _, %{assigns: %{data: %{money: true}}} = socket) do
    %{actor: actor, org: org, key: key, visit: visit} = socket.assigns

    result =
      in_block(socket, :payments, fn -> Payments.charge(actor, org, key, [visit], :link) end)

    finish(socket, %{}, result)
  end

  defp command(
         "apply-pass",
         %{"values" => values},
         %{assigns: %{data: %{benefits: true}}} = socket
       ) do
    %{actor: actor, org: org, key: key, visit: visit} = socket.assigns

    result =
      with pass when is_integer(pass) <- id(values["pass"]),
           do: Passes.apply_to_booking(actor, org, key, pass, visit)

    finish(socket, values, result)
  end

  defp command(
         "apply-certificate",
         %{"values" => values},
         %{assigns: %{data: %{benefits: true}}} = socket
       ) do
    %{actor: actor, org: org, key: key, visit: visit} = socket.assigns

    result =
      with card when is_integer(card) <- id(values["card"]),
           amount when is_integer(amount) and amount > 0 <- FinanceLive.minor(values["credit"]) do
        in_block(socket, :passes_and_gift_cards, fn ->
          Certificates.redeem(actor, org, key, card, visit, amount)
        end)
      end

    finish(socket, values, result)
  end

  defp command(_, _, socket), do: socket

  defp in_block(socket, block, fun) do
    %{actor: actor, org: org} = socket.assigns
    Access.run_in_block(actor, org, :member, block, fn _ -> fun.() end, "FOR NO KEY UPDATE")
  end

  defp finish(socket, _values, {:ok, _}) do
    send(self(), :visit_changed)
    socket |> assign(notice: gettext("Операция сохранена."), error: nil, draft: %{}) |> refresh()
  end

  defp finish(socket, values, {:error, reason}),
    do: assign(socket, error: FinanceLive.message(reason), notice: nil, draft: values)

  defp finish(socket, values, _), do: finish(socket, values, {:error, :invalid_input})

  defp open_to_charge?(data) do
    data.money and data.balance > 0 and data.booking.status in [:confirmed, :completed] and
      not data.booking.payment_hold and not Enum.any?(data.entries, & &1.share.active)
  end

  defp open_to_cover?(data) do
    data.benefits and data.booking.status == :confirmed and not data.booking.payment_hold and
      is_nil(data.pass) and data.credit == 0 and not Enum.any?(data.entries, & &1.share.active)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} phx-hook="AdminForms">
      <section :if={@data} id="visit-finance" class="saved-visit-order admin-stack" aria-label={gettext("Оплата визита")}>
        <% item = @data %>
        <% currency = item.booking.currency %>
        <div class="finance-heading"><h3>{gettext("Оплата")}</h3>
          <SaladUI.Button.button variant="outline" :if={item.entries != []} type="button" class="work-button work-outline" phx-click="refresh" phx-target={@myself}>{gettext("Обновить")}</SaladUI.Button.button>
        </div>
        <dl class="finance-summary">
          <div><dt>{gettext("Стоимость")}</dt><dd>{booking_price(item.booking.price_minor, currency)}</dd></div>
          <div :if={item.money}><dt>{gettext("Получено")}</dt><dd>{booking_price(item.paid, currency)}</dd></div>
          <div :if={item.credit > 0}><dt>{gettext("Зачёт сертификата")}</dt><dd>{booking_price(item.credit, currency)}</dd></div>
          <div><dt>{gettext("К оплате")}</dt><dd>{booking_price(item.balance, currency)}</dd></div>
        </dl>
        <p :if={@error} role="alert" class="work-alert">{@error}</p>
        <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
        <div :if={item.pass} class="finance-line">
          <.link :if={item.benefits} navigate={FinanceLive.path(@org, :passes, item.booking.branch_id, %{"detail" => item.pass.pass_id})} class="work-inline-link">
            {gettext("Абонемент №")}{item.pass.pass_id}
          </.link>
          <SaladUI.Badge.badge class="work-badge">{FinanceLive.label(item.pass.status)}</SaladUI.Badge.badge>
        </div>
        <RitmicaWeb.TableCollection.collection :let={page_rows} id="visit-payment-rows" rows={if(item.money, do: item.entries, else: [])} orders={[]}>
          <div :for={entry <- page_rows} class="admin-stack">
            <div class="finance-line">
              <.link navigate={FinanceLive.path(@org, :payments, item.booking.branch_id, %{"detail" => entry.payment.id, "op" => @key})} data-visit-exit
                class="work-inline-link">{FinanceLive.kind(entry.payment.kind)} №{entry.payment.id}</.link>
              <strong>{booking_price(entry.share.amount_minor, currency)}</strong>
            </div>
            <FinanceLive.checkout_link checkout={entry.checkout} />
            <p :for={refund <- entry.refunds} class="work-hint">
              {gettext("Возврат:")} {FinanceLive.label(refund.status)} {booking_price(refund.amount_minor, currency)}
            </p>
            <p :if={entry.decision && entry.decision.status == :review} class="work-hint">
              {gettext("Ожидает решения. Предложено вернуть")} {booking_price(entry.decision.suggested_minor, currency)}
            </p>
            <.link :if={item.refunds && entry.refundable_minor > 0}
              navigate={FinanceLive.path(@org, :payments, item.booking.branch_id, %{"detail" => entry.payment.id, "op" => @key})}
              data-visit-exit class="work-button work-outline">{gettext("Оформить возврат")}</.link>
          </div>
        </RitmicaWeb.TableCollection.collection>
        <div :if={open_to_charge?(item)} class="finance-actions">
          <RitmicaWeb.Disclosure.section trigger_class="work-button work-outline">
            <:title>{gettext("Оплата на месте")}</:title>
            <form data-admin-editor data-editor-key={@key} id="visit-finance-cash" class="finance-form" phx-submit="cash" phx-target={@myself}>
              <p class="work-hint">{gettext("Принять")} {booking_price(item.balance, currency)}</p>
              <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Сохраняем…")}>{gettext("Подтвердить приём")}</SaladUI.Button.button>
            </form>
          </RitmicaWeb.Disclosure.section>
          <RitmicaWeb.Disclosure.section :if={item.stores != []} trigger_class="work-button work-outline">
            <:title>{gettext("Создать ссылку")}</:title>
            <form data-admin-editor data-editor-key={@key} id="visit-finance-link" class="finance-form" phx-submit="link" phx-target={@myself}>
              <p class="work-hint">{gettext("К оплате")} {booking_price(item.balance, currency)}</p>
              <p :for={store <- item.stores} class="work-hint">
                {gettext("Магазин организации")}: {store.provider} №{store.account_ref}
              </p>
              <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Создаём…")}>{gettext("Создать ссылку")}</SaladUI.Button.button>
            </form>
          </RitmicaWeb.Disclosure.section>
        </div>
        <div :if={open_to_cover?(item)} class="finance-actions">
          <RitmicaWeb.Disclosure.section :if={item.passes != []} trigger_class="work-button work-outline">
            <:title>{gettext("Применить абонемент")}</:title>
            <form data-admin-editor data-editor-key={@key} id="visit-finance-pass" class="finance-form" phx-submit="apply-pass" phx-target={@myself}>
              <.field name="values[pass]" label={gettext("Абонемент, остаток после резерва")} type="select" value={@draft["pass"]}
                options={Enum.map(item.passes, &{gettext("№%{value1}, %{value2} из %{value3}", value1: &1.id, value2: &1.available - 1, value3: &1.total), &1.id})} required />
              <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Резервируем…")}>{gettext("Подтвердить резерв")}</SaladUI.Button.button>
            </form>
          </RitmicaWeb.Disclosure.section>
          <RitmicaWeb.Disclosure.section :if={item.cards != []} trigger_class="work-button work-outline">
            <:title>{gettext("Применить сертификат")}</:title>
            <form data-admin-editor data-editor-key={@key} id="visit-finance-certificate" class="finance-form" phx-submit="apply-certificate" phx-target={@myself}>
              <.field name="values[card]" label={gettext("Сертификат, доступный остаток")} type="select" value={@draft["card"]}
                options={Enum.map(item.cards, &{"№#{&1.id}, #{booking_price(&1.available_minor, currency)}", &1.id})} required />
              <.field name="values[credit]" label={gettext("Сумма зачёта, %{currency}", currency: currency)} inputmode="decimal" value={@draft["credit"]} required />
              <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Применяем…")}>{gettext("Подтвердить зачёт")}</SaladUI.Button.button>
            </form>
          </RitmicaWeb.Disclosure.section>
        </div>
      </section>
    </div>
    """
  end
end
