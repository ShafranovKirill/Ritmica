defmodule RitmicaWeb.GroupsLive.SessionCard.RollCall do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  import Phoenix.Component
  alias Ritmica.Scheduling.AttendanceSheet
  alias Ritmica.Scheduling.Visit
  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.GroupsLive.Workspace, only: [refresh: 1, in_groups: 3, message: 1]

  def record(
        "attendance",
        %{"booking" => raw, "revision" => revision, "state" => state},
        socket
      ) do
    with %{status: :confirmed, payment_hold: false} = booking <- participant(socket, raw),
         false <- socket.assigns.data.details.closing?,
         rev when is_integer(rev) <- id(revision),
         attendance when not is_nil(attendance) <-
           %{"waiting" => :waiting, "acknowledged" => :acknowledged, "arrived" => :arrived}[state] do
      %{data: data, actor: actor} = socket.assigns

      result =
        in_groups(data, actor, fn ->
          Visit.mark_attendance(
            actor,
            data.org.id,
            booking.id,
            rev,
            "class:#{actor}:#{booking.id}:#{rev}:#{state}",
            attendance
          )
        end)

      attendance_feedback(socket, result, gettext("Отметка сохранена."))
    else
      _ -> assign(socket, notice: gettext("Отметка недоступна. Откройте визит для просмотра."))
    end
  end

  def record("close-attendance", _, %{assigns: %{data: data, actor: actor}} = socket) do
    attendance_feedback(
      socket,
      AttendanceSheet.close(actor, data.org.id, data.details.session.id),
      gettext("Ведомость закрыта.")
    )
  end

  def record(
        "correct-attendance",
        %{"booking" => booking, "revision" => revision, "attendance" => raw, "reason" => reason},
        %{assigns: %{data: data, actor: actor}} = socket
      ) do
    attendance = %{"waiting" => :waiting, "arrived" => :arrived}[raw]

    attendance_feedback(
      socket,
      AttendanceSheet.correct(
        actor,
        data.org.id,
        data.details.session.id,
        id(booking),
        id(revision),
        attendance,
        reason
      ),
      gettext("Отметка явки исправлена.")
    )
  end

  def record(_, _, socket), do: socket

  def participant(%{assigns: %{data: %{page: :session, details: details}}}, raw) do
    Enum.find_value(details.participants, fn row ->
      if row.booking.id == id(raw), do: row.booking
    end)
  end

  def participant(_, _), do: nil

  defp attendance_feedback(socket, {:ok, _} = result, text),
    do: socket |> assign(attendance_editor: nil) |> feedback(result, text)

  defp attendance_feedback(socket, result, text), do: feedback(socket, result, text)

  def feedback(socket, {:ok, _}, text), do: assign(refresh(socket), notice: text)
  def feedback(socket, {:error, reason}, _), do: assign(refresh(socket), notice: message(reason))
end
