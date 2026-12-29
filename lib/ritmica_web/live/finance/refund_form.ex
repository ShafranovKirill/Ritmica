defmodule RitmicaWeb.FinanceLive.RefundForm do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, booking_price: 2]
  import RitmicaWeb.FinanceFields, only: [minor: 1, message: 1]
  alias Ritmica.Payments

  @impl true
  def mount(socket), do: {:ok, assign(socket, draft: %{}, error: nil, notice: nil)}

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <RitmicaWeb.WorkplaceControls.alert :if={@error}>{@error}</RitmicaWeb.WorkplaceControls.alert>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <form :if={@refundable > 0}
        id={"finance-refund-#{@booking}"} phx-submit="refund" phx-target={@myself} class="finance-form">
        <h3>{gettext("Оформить возврат")}</h3>
        <p class="work-hint">{gettext("Доступно")} {booking_price(@refundable, @currency)}</p>
        <.field label={gettext("Сумма")} unit={RitmicaWeb.Values.currency_unit(@currency)} name="values[amount]" inputmode="decimal" value={@draft["amount"]} required />
        <.field label={gettext("Основание")} name="values[reason]" type="textarea" value={@draft["reason"]} maxlength="1000" required />
        <RitmicaWeb.WorkplaceControls.button variant="outline" phx-disable-with={gettext("Оформляем…")}>{gettext("Подтвердить возврат")}</RitmicaWeb.WorkplaceControls.button>
      </form>
    </div>
    """
  end

  @impl true
  def handle_event("refund", %{"values" => values}, socket) when is_map(values) do
    %{
      actor: actor,
      org: org,
      branch: branch,
      attempt: attempt,
      booking: booking,
      key: key,
      work_token: token
    } =
      socket.assigns

    result =
      with {:ok, _} <- RitmicaWeb.WorkplaceAuth.current(token, "staff", actor),
           amount when is_integer(amount) <- minor(values["amount"]),
           reason when is_binary(reason) <- values["reason"] do
        Payments.refund_operation(actor, org, branch, attempt, booking, key, amount, reason)
      else
        {:error, reason} -> {:error, reason}
        _ -> {:error, :invalid_input}
      end

    case result do
      {:ok, _} ->
        send(self(), :finance_record_changed)

        {:noreply,
         assign(socket, draft: values, error: nil, notice: gettext("Операция сохранена."))}

      {:error, reason} ->
        {:noreply, assign(socket, draft: values, error: message(reason), notice: nil)}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}
end
