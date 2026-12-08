defmodule RitmicaWeb.FinanceLive.RefundForm do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, booking_price: 2]
  import RitmicaWeb.FinanceLive, only: [minor: 1, message: 1]
  alias Ritmica.{Access, Payments, Workplace}
  alias Ritmica.Payments.Refunds

  @impl true
  def mount(socket), do: {:ok, assign(socket, draft: %{}, error: nil, notice: nil)}

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <p :if={@error} class="work-alert" role="alert">{@error}</p>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <form :if={@refundable > 0}
        id={"finance-refund-#{@booking}"} phx-submit="refund" phx-target={@myself} class="finance-form">
        <h3>{gettext("Оформить возврат")}</h3>
        <p class="work-hint">{gettext("Доступно")} {booking_price(@refundable, @currency)}</p>
        <.field label={gettext("Сумма, %{currency}", currency: @currency)} name="values[amount]" inputmode="decimal" value={@draft["amount"]} required />
        <.field label={gettext("Основание")} name="values[reason]" type="textarea" value={@draft["reason"]} maxlength="1000" required />
        <SaladUI.Button.button class="work-button work-outline" phx-disable-with={gettext("Оформляем…")}>{gettext("Подтвердить возврат")}</SaladUI.Button.button>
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
      with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(token, "staff"),
           amount when is_integer(amount) <- minor(values["amount"]),
           reason when is_binary(reason) <- values["reason"] do
        Access.run_in_block(
          actor,
          org,
          :member,
          :payments,
          fn _ ->
            with {:ok, %{entries: entries}} <-
                   Payments.operation_details(actor, org, branch, attempt),
                 true <- Enum.any?(entries, &(&1.share.booking_id == booking and &1.share.active)) do
              Refunds.decide(actor, org, "#{key}:#{booking}", booking, amount, reason)
            else
              false -> {:error, :not_found}
              error -> error
            end
          end,
          "FOR NO KEY UPDATE"
        )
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
