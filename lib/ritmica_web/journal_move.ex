defmodule RitmicaWeb.JournalMove do
  @moduledoc false
  use Phoenix.Component

  alias Ritmica.{Access, Bookings, Scheduling, Workplace}
  alias Ritmica.Scheduling.Visit

  def preview(assigns, id, performer, wall) do
    %{actor: actor, organization: org, branch: branch, rows: rows} = assigns

    with %{booking: source} <- Enum.find(rows, &(&1.booking.id == id)),
         {:ok, %{status: :confirmed, payment_hold: false, session_id: nil} = visit} <-
           Visit.get(actor, org.id, id),
         true <- visit.branch_id == branch.id and source.revision == visit.revision,
         %{} = target <- Enum.find(assigns.performers, &(&1.id == performer)),
         {:ok, naive} <- NaiveDateTime.from_iso8601(wall),
         {:ok, start} <- DateTime.from_naive(naive, branch.time_zone),
         true <-
           performer != visit.performer.id or DateTime.compare(start, visit.starts_at) != :eq,
         day = DateTime.to_date(start),
         true <-
           day in Date.range(
             assigns.period_start,
             Date.add(assigns.period_start, if(assigns.view == "week", do: 6, else: 0))
           ),
         {:ok, %{slots: options}} <-
           Scheduling.reschedule_availability(actor, org.id, branch.id, id, day, performer),
         slot when not is_nil(slot) <-
           Enum.find(options, &(DateTime.compare(&1.starts_at, start) == :eq)) do
      {:ok,
       %{
         id: id,
         revision: visit.revision,
         key: Workplace.random_token(),
         customer: visit.customer.name,
         service: visit.service,
         original: %{
           performer: visit.performer.name,
           time: interval(visit.starts_at, visit.ends_at, branch)
         },
         target: %{performer: target.name, time: interval(slot.starts_at, slot.ends_at, branch)},
         request: %{
           branch_id: branch.id,
           service_id: visit.service_id,
           performer_id: performer,
           starts_at: slot.starts_at,
           comment: visit.comment
         }
       }}
    else
      {:ambiguous, _, _} ->
        {:error, "Это время встречается дважды. Выберите смещение в редакторе визита."}

      _ ->
        {:error, "Перенос недоступен. Проверьте свободное время и услуги сотрудника."}
    end
  end

  def confirm(actor, org, move) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      if member.role in [:owner, :admin] do
        Bookings.staff_reschedule(actor, org, move.key, move.id, move.revision, move.request)
      else
        {:error, :forbidden}
      end
    end)
  end

  def error({:stale, _}), do: "Запись изменилась. Проверьте её в журнале и повторите перенос."
  def error({:unavailable, _}), do: "Это время уже занято. Выберите другой интервал."

  def error(:payment_adjustment_required),
    do: "Условия оплаты изменятся. Выберите равнозначную запись."

  def error(:payment_pending), do: "Дождитесь сверки платежа и повторите перенос."
  def error(_), do: "Перенос не выполнен. Проверьте доступность времени и состояние записи."

  defp interval(first, last, branch) do
    first = DateTime.shift_zone!(first, branch.time_zone)
    last = DateTime.shift_zone!(last, branch.time_zone)

    finish =
      if DateTime.to_date(first) == DateTime.to_date(last), do: "%H:%M", else: "%d.%m.%Y %H:%M"

    Calendar.strftime(first, "%d.%m.%Y %H:%M") <> "–" <> Calendar.strftime(last, finish)
  end

  attr(:move, :map, required: true)

  def dialog(assigns) do
    ~H"""
    <dialog id="journal-move-confirm" data-booking={@move[:id]} class="journal-move-confirm" phx-hook="JournalMoveConfirm"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")} aria-labelledby="journal-move-title">
      <h2 id="journal-move-title">{if @move[:error], do: "Не удалось перенести запись", else: "Перенести запись?"}</h2>
      <%= if @move[:error] do %>
        <p role="alert">{@move.error}</p>
      <% else %>
        <p>{@move.customer} · {@move.service}</p>
        <dl>
          <div :for={{label, value} <- [{"Было", @move.original}, {"Станет", @move.target}]}>
            <dt>{label}</dt><dd><strong>{value.time}</strong><span>{value.performer}</span></dd>
          </div>
        </dl>
      <% end %>
      <footer>
        <SaladUI.Button.button id="journal-move-cancel" autofocus class="work-button work-outline" type="button" phx-click="cancel-move">{if @move[:error], do: "Закрыть", else: "Отмена"}</SaladUI.Button.button>
        <SaladUI.Button.button :if={!@move[:error]} class="work-button work-primary" type="button" phx-click="confirm-move" phx-value-key={@move.key} phx-disable-with="Переносим…">Перенести</SaladUI.Button.button>
      </footer>
    </dialog>
    """
  end
end
