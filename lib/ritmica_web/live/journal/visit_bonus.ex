defmodule RitmicaWeb.VisitBonus do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1]
  alias Ritmica.{CRM, Workplace}

  @impl true
  def mount(socket), do: {:ok, assign(socket, error: nil)}

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> load_entry()}

  @impl true
  def handle_event("award", %{"points" => raw, "reason" => reason}, socket)
      when is_binary(raw) and is_binary(reason) do
    %{actor: actor, org: org, visit: visit, work_token: token} = socket.assigns

    with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(token, "staff"),
         {points, ""} when points in 1..1_000_000 <- Integer.parse(raw),
         {:ok, entry} <- CRM.award(actor, org, visit, points, String.trim(reason)) do
      {:noreply, assign(socket, entry: entry, error: nil)}
    else
      {:error, :idempotency_conflict} ->
        {:noreply,
         socket |> load_entry() |> assign(error: gettext("За этот визит уже начислены бонусы."))}

      _ ->
        {:noreply,
         assign(socket, error: gettext("Проверьте количество баллов, причину и доступ к визиту."))}
    end
  end

  defp load_entry(socket) do
    %{actor: actor, org: org, visit: visit, customer: customer} = socket.assigns

    case CRM.bonus_balance(actor, org, customer) do
      {:ok, balance} ->
        assign(socket, entry: Enum.find(balance.entries, &(&1.booking_id == visit)))

      _ ->
        assign(socket, entry: nil)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id}>
      <SaladUI.Card.card class="work-card admin-card admin-stack">
        <h3>{gettext("Бонусы за визит")}</h3>
        <p :if={@error} class="work-alert" role="alert">{@error}</p>
        <p :if={@entry} role="status"><strong>+{@entry.points}</strong> · {@entry.reason}</p>
        <form :if={!@entry} id={"#{@id}-form"} phx-submit="award" phx-target={@myself} class="finance-filters">
          <.field name="points" label={gettext("Баллы")} type="number" min="1" max="1000000" required />
          <.field name="reason" label={gettext("Причина")} required maxlength="200" />
          <SaladUI.Button.button class="work-button work-outline" phx-disable-with={gettext("Начисляем…")}>{gettext("Начислить бонусы")}</SaladUI.Button.button>
        </form>
      </SaladUI.Card.card>
    </section>
    """
  end
end
