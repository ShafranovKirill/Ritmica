defmodule RitmicaWeb.JournalBooking do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.{Bookings, Workplace}
  alias Ritmica.Scheduling.{Journal, Visit}
  alias RitmicaWeb.AdminFields

  @attendance %{"waiting" => :waiting, "acknowledged" => :acknowledged, "arrived" => :arrived}

  def group_details(actor, org, branch, id) do
    with {:ok, details} <- Ritmica.Scheduling.Groups.session(actor, org, branch, id) do
      session = details.session

      participants =
        for %{booking: booking, name: name} <- details.participants,
            booking.status in [:confirmed, :completed] do
          %{
            name: name,
            seats: booking.seats,
            label:
              RitmicaWeb.GroupsLive.SessionCard.ParticipantStatus.attendance_label(
                booking,
                session
              )
          }
        end

      label =
        cond do
          session.cancelled_at -> gettext("Отменено")
          details.closing? -> gettext("Отменяется")
          session.attendance_closed_at -> gettext("Посещаемость закрыта")
          not DateTime.before?(DateTime.utc_now(), session.ends_at) -> gettext("Прошло")
          not DateTime.before?(DateTime.utc_now(), session.starts_at) -> gettext("Идёт")
          details.remaining == 0 -> gettext("Мест нет")
          true -> gettext("Запланировано")
        end

      {:ok,
       %{
         label: label,
         participants: participants,
         booked: session.capacity - details.remaining,
         capacity: session.capacity
       }}
    end
  end

  def details(actor, org, id) do
    with {:ok, visit} <- Visit.get(actor, org, id) do
      due =
        case Journal.booking_due(actor, org, id) do
          {:ok, minor} -> AdminFields.booking_price(minor, visit.currency)
          _ -> nil
        end

      {:ok,
       %{
         customer: visit.customer.name,
         total: AdminFields.booking_price(visit.price_minor, visit.currency),
         due: due,
         revision: visit.revision,
         status: if(visit.status == :confirmed, do: visit.attendance, else: visit.status),
         allowed: allowed_statuses(visit),
         durationMinutes: DateTime.diff(visit.ends_at, visit.starts_at, :minute),
         key: Workplace.random_token()
       }}
    end
  end

  defp allowed_statuses(%{can_edit_comment: false}), do: []

  defp allowed_statuses(visit) do
    now = DateTime.now!(visit.timezone)

    attendance =
      cond do
        not DateTime.before?(now, visit.ends_at) ->
          []

        DateTime.to_date(now) == DateTime.to_date(visit.starts_at) ->
          ~w(waiting acknowledged arrived)

        true ->
          ~w(waiting acknowledged)
      end

    if DateTime.before?(now, visit.starts_at), do: attendance, else: attendance ++ ["no_show"]
  end

  def change_status(
        actor,
        org,
        id,
        %{"revision" => revision, "key" => key, "status" => status} = params
      )
      when is_integer(revision) and revision > 0 and is_binary(key) do
    case Map.fetch(@attendance, status) do
      {:ok, value} ->
        Visit.mark_attendance(actor, org, id, revision, key, value)

      :error when status == "no_show" ->
        Bookings.staff_transition(
          actor,
          org,
          key,
          id,
          revision,
          :no_show,
          params["reason"],
          :studio
        )

      :error ->
        {:error, :invalid_input}
    end
  end

  def change_status(_, _, _, _), do: {:error, :invalid_input}

  def error_message({:stale, _}), do: gettext("Запись уже изменили. Откройте панель заново.")
  def error_message(:invalid_reason), do: gettext("Введите причину неявки (до 255 символов).")

  def error_message(reason)
      when reason in [:command_unavailable, :too_early, :invalid_transition],
      do: gettext("Этот статус сейчас недоступен для записи.")

  def error_message(_), do: gettext("Не удалось изменить статус записи.")
end
