defmodule RitmicaWeb.GroupsLive.SessionCard do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]

  import RitmicaWeb.GroupsLive.Workspace,
    only: [refresh: 1, in_groups: 3, in_groups: 4, local: 2, local: 3, message: 1]

  import RitmicaWeb.GroupsLive, only: [manager?: 1]

  alias Ritmica.{Bookings, Customers, Notes, ShiftCancellations, Workplace}
  alias Ritmica.Scheduling.{AttendanceSheet, Calendar, Groups, Visit}
  alias RitmicaWeb.GroupsLive

  @journal_params RitmicaWeb.JournalPaths.filter_keys()

  @impl true
  def mount(socket), do: {:ok, assign(socket, revision: nil, pending_notice: nil)}

  @impl true
  def update(assigns, socket) do
    assigns = Map.merge(%{drawer_base: nil, editing?: false}, assigns)

    socket =
      if assigns.revision != socket.assigns.revision do
        notice =
          case {socket.assigns.pending_notice, assigns.data.operation} do
            {{id, notice}, %{cancellation: %{id: id}}} -> notice
            _ -> nil
          end

        assign(socket,
          key: Workplace.random_token(),
          schedule_preview: nil,
          schedule_draft: %{},
          search: "",
          matches: nil,
          selected: nil,
          challenge: nil,
          note: "",
          notice: notice,
          pending_notice: nil
        )
      else
        if socket.assigns.editing? != assigns.editing?,
          do: assign(socket, schedule_preview: nil, schedule_draft: %{}),
          else: socket
      end

    socket = assign(socket, assigns)
    {:ok, assign(socket, trainer_options: trainer_options(socket))}
  end

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)

    if socket.assigns.data do
      socket = command(event, params, socket)

      if socket.assigns.drawer_base &&
           event in ~w(apply-schedule replace-trainer public-booking-mode participant-book attendance correct-attendance close-attendance participant-cancel session-note cancel-confirm) do
        send(self(), :schedule_record_changed)
      end

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       assign(socket, notice: gettext("Связь с сервером прервалась. Повторите действие."))}
  end

  def editable?(%{kind: kind, org: org, details: %{session: session} = details}) do
    GroupsLive.can_schedule?(org, kind) && !details.closing? && !session.cancelled_at &&
      !session.attendance_closed_at && DateTime.after?(session.starts_at, DateTime.utc_now())
  end

  def editable?(_), do: false

  defp trainer_options(%{assigns: %{editing?: true, data: %{kind: :group} = data, actor: actor}}) do
    with {:ok, catalog} <- GroupsLive.Workspace.creation(actor, data.org, data.branch),
         trainers <- GroupsLive.Workspace.trainers(catalog, data.details.session.service_id) do
      for trainer <- trainers,
          trainer.id != data.details.session.performer_id,
          do: {trainer.name, trainer.id}
    else
      _ -> []
    end
  end

  defp trainer_options(_), do: []

  defp command(
         "participant-search",
         %{"q" => raw},
         %{assigns: %{data: %{page: :session} = data, actor: actor}} = socket
       )
       when is_binary(raw) do
    query = raw |> String.slice(0, 100) |> String.trim()
    socket = assign(socket, search: query, matches: nil, selected: nil, notice: nil)

    if manager?(data.org) and data.details.can_book? and String.length(query) >= 2 do
      by_phone? = Regex.match?(~r/^\+?[0-9 ()-]+$/, query)
      filter = {if(by_phone?, do: :phone, else: :name), query}

      case Customers.search(actor, data.org.id, data.branch.id, filter, 15) do
        {:ok, %{rows: rows}} -> assign(socket, matches: rows)
        {:error, reason} -> assign(socket, notice: message(reason))
      end
    else
      socket
    end
  end

  defp command("change-schedule", params, socket) do
    assign(socket,
      schedule_draft: Map.take(params, ~w(day time capacity)),
      schedule_preview: nil,
      notice: nil
    )
  end

  defp command("preview-schedule", params, socket) do
    socket = command("change-schedule", params, socket)
    a = socket.assigns

    with {:ok, day} <- Date.from_iso8601(params["day"] || ""),
         {:ok, time} <- Time.from_iso8601((params["time"] || "") <> ":00"),
         [instant] <- Calendar.local_times(day, time, a.data.branch),
         capacity when is_integer(capacity) and capacity > 0 <-
           if(a.data.kind == :personal, do: 1, else: id(params["capacity"])) do
      d = a.data.details
      bookings = for %{booking: b} <- d.participants, b.status in [:confirmed, :completed], do: b

      preview = %{
        start: instant,
        capacity: capacity,
        seats: Enum.sum_by(bookings, & &1.seats),
        expected: Ritmica.Scheduling.Groups.session_revision(d.session, bookings)
      }

      assign(socket, schedule_preview: preview, notice: nil)
    else
      _ ->
        assign(socket,
          schedule_preview: nil,
          notice: gettext("Проверьте дату, время и вместимость.")
        )
    end
  end

  defp command("apply-schedule", _, %{assigns: %{schedule_preview: %{} = preview}} = socket) do
    a = socket.assigns

    case Ritmica.Scheduling.Groups.change_session(
           a.actor,
           a.data.org.id,
           a.data.branch.id,
           a.data.details.session.id,
           preview.start,
           preview.capacity,
           preview.expected,
           a.data.kind
         ) do
      {:ok, _} ->
        socket
        |> refresh()
        |> assign(
          schedule_preview: nil,
          schedule_draft: %{},
          notice: gettext("Расписание занятия обновлено.")
        )

      _ ->
        assign(socket,
          schedule_preview: nil,
          notice:
            gettext("Сохранить не удалось. Проверьте состав, доступность тренера и вместимость.")
        )
    end
  end

  defp command(
         "replace-trainer",
         %{"trainer" => raw},
         %{assigns: %{editing?: true, data: data, actor: actor}} = socket
       ) do
    with true <- data.kind == :group && editable?(data),
         trainer when is_integer(trainer) <- id(raw),
         true <- Enum.any?(trainer_options(socket), &(elem(&1, 1) == trainer)),
         session = data.details.session,
         {:ok, _} <-
           Groups.replace(
             actor,
             data.org.id,
             session.series_id,
             {{:session, session.id}, [session.id]},
             trainer
           ) do
      socket |> refresh() |> assign(notice: gettext("Тренер заменён."), schedule_preview: nil)
    else
      _ ->
        assign(socket,
          notice: gettext("Не удалось заменить тренера. Проверьте его доступность на это время.")
        )
    end
  end

  defp command("public-booking-mode", %{"mode" => mode}, socket) do
    %{data: data, actor: actor} = socket.assigns

    with true <- manager?(data.org),
         mode when not is_nil(mode) <-
           %{"online" => :online, "phone" => :phone, "hidden" => :hidden}[mode],
         {:ok, _} <-
           Ritmica.Scheduling.Groups.set_public_booking_mode(
             actor,
             data.org.id,
             data.branch.id,
             data.details.session.id,
             mode,
             data.kind
           ) do
      socket |> refresh() |> assign(notice: gettext("Режим записи на занятие сохранён."))
    else
      _ -> assign(socket, notice: gettext("Не удалось изменить режим записи на занятие."))
    end
  end

  defp command("participant-select", %{"id" => raw}, socket) do
    selected = Enum.find(socket.assigns.matches || [], &(&1.id == id(raw)))
    assign(socket, selected: selected)
  end

  defp command(
         "participant-book",
         %{"key" => key},
         %{
           assigns: %{
             data: %{page: :session} = data,
             actor: actor,
             selected: %{id: customer},
             key: key
           }
         } = socket
       ) do
    request = %{branch_id: data.branch.id, session_id: data.details.session.id}

    if manager?(data.org) do
      result =
        in_groups(data, actor, fn ->
          Bookings.book(actor, data.org.id, key, customer, [request])
        end)

      socket = refresh(socket)

      case result do
        {:ok, _} ->
          assign(socket,
            selected: nil,
            search: "",
            matches: nil,
            key: Workplace.random_token(),
            notice:
              if(data.kind == :personal,
                do: gettext("Клиент записан."),
                else: gettext("Участник записан.")
              )
          )

        {:error, {:unavailable, _}} ->
          assign(socket, notice: seat_error(socket.assigns.data))

        {:error, :unavailable} ->
          assign(socket, notice: seat_error(socket.assigns.data))

        {:error, reason} ->
          assign(socket, notice: message(reason))
      end
    else
      socket
    end
  end

  defp command(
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

      feedback(socket, result, gettext("Отметка сохранена."))
    else
      _ -> assign(socket, notice: gettext("Отметка недоступна. Откройте визит для просмотра."))
    end
  end

  defp command("close-attendance", _, %{assigns: %{data: data, actor: actor}} = socket) do
    feedback(
      socket,
      AttendanceSheet.close(actor, data.org.id, data.details.session.id),
      gettext("Ведомость закрыта.")
    )
  end

  defp command(
         "correct-attendance",
         %{"booking" => booking, "revision" => revision, "attendance" => raw, "reason" => reason},
         %{assigns: %{data: data, actor: actor}} = socket
       ) do
    attendance = %{"waiting" => :waiting, "arrived" => :arrived}[raw]

    feedback(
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

  defp command("participant-cancel", %{"id" => raw, "revision" => revision}, socket) do
    with %{status: :confirmed, payment_hold: false} = booking <- participant(socket, raw),
         rev when is_integer(rev) <- id(revision),
         %{data: data, actor: actor} <- socket.assigns,
         true <- manager?(data.org) and not data.details.closing? do
      result =
        in_groups(data, actor, fn ->
          Bookings.staff_transition(
            actor,
            data.org.id,
            "class:cancel:#{actor}:#{booking.id}:#{rev}",
            booking.id,
            rev,
            :cancelled,
            gettext("Отмена участия"),
            :studio
          )
        end)

      feedback(socket, result, gettext("Участие отменено."))
    else
      _ -> assign(socket, notice: gettext("Отмена недоступна. Откройте визит для просмотра."))
    end
  end

  defp command(
         "session-note",
         %{"body" => body, "key" => key},
         %{assigns: %{data: %{page: :session} = data, actor: actor, key: key}} = socket
       )
       when is_binary(body) do
    result =
      in_groups(data, actor, fn ->
        Notes.create_session_note(actor, data.org.id, data.details.session.id, body, key)
      end)

    socket = feedback(socket, result, gettext("Заметка сохранена."))

    case result do
      {:ok, _} -> assign(socket, note: "", key: Workplace.random_token())
      _ -> assign(socket, note: body)
    end
  end

  defp command(
         "cancel-preview",
         %{"reason" => reason},
         %{assigns: %{data: %{page: :session}}} = socket
       ),
       do: cancellation_preview(socket, reason, nil)

  defp command(
         "cancel-code",
         _,
         %{assigns: %{data: %{operation: %{cancellation: row}} = data} = assigns} = socket
       )
       when row.status == :preview do
    case ShiftCancellations.request_code(
           assigns.actor,
           data.org.id,
           row.id,
           row.digest,
           assigns.browser,
           assigns.ip
         ) do
      {:ok, challenge} ->
        assign(socket,
          challenge: %{id: row.id, digest: row.digest, token: challenge},
          notice: gettext("Код отправлен на почту.")
        )

      {:error, :stale_preview} ->
        recalculate(socket, row.reason)

      {:error, reason} ->
        assign(socket, notice: message(reason))
    end
  end

  defp command(
         "cancel-confirm",
         %{"code" => code},
         %{
           assigns:
             %{
               data: %{operation: %{cancellation: row}} = data,
               challenge: %{id: id, digest: digest, token: challenge}
             } = assigns
         } = socket
       )
       when row.status == :preview and row.id == id and row.digest == digest do
    with {:ok, proof} <-
           ShiftCancellations.confirm_code(
             assigns.actor,
             data.org.id,
             row.id,
             row.digest,
             assigns.browser,
             challenge,
             code
           ),
         {:ok, _} <-
           in_groups(
             data,
             assigns.actor,
             fn ->
               ShiftCancellations.confirm(assigns.actor, data.org.id, row.id, row.digest, proof)
             end,
             "FOR NO KEY UPDATE"
           ) do
      socket |> assign(challenge: nil, notice: gettext("Отмена запущена.")) |> refresh()
    else
      {:error, :stale_preview} -> recalculate(socket, row.reason)
      {:error, reason} -> assign(socket, notice: message(reason))
    end
  end

  defp command(_, _, socket), do: socket

  defp cancellation_preview(
         %{assigns: %{data: data, actor: actor, params: params}} = socket,
         reason,
         notice
       ) do
    result =
      in_groups(
        data,
        actor,
        fn ->
          ShiftCancellations.preview_session(actor, data.org.id, data.details.session.id, reason)
        end,
        "FOR NO KEY UPDATE"
      )

    case result do
      {:ok, row} ->
        socket
        |> assign(pending_notice: {row.id, notice})
        |> push_patch(
          to: current_session(data, params, socket.assigns.drawer_base, %{"operation" => row.id}),
          replace: true
        )

      {:error, reason} ->
        assign(socket, notice: message(reason))
    end
  end

  defp recalculate(socket, reason),
    do:
      cancellation_preview(
        socket,
        reason,
        gettext("Состав изменился. Проверьте новый расчёт и запросите новый код.")
      )

  defp participant(%{assigns: %{data: %{page: :session, details: details}}}, raw) do
    Enum.find_value(details.participants, fn row ->
      if row.booking.id == id(raw), do: row.booking
    end)
  end

  defp participant(_, _), do: nil

  defp feedback(socket, {:ok, _}, text), do: assign(refresh(socket), notice: text)
  defp feedback(socket, {:error, reason}, _), do: assign(refresh(socket), notice: message(reason))

  defp seat_error(%{kind: :personal, details: %{remaining: count}}) when count <= 0,
    do: gettext("Это время уже занято.")

  defp seat_error(%{kind: :personal}),
    do: gettext("Не удалось записать клиента. Проверьте расписание.")

  defp seat_error(%{details: %{remaining: count}}) when count <= 0,
    do: gettext("Мест нет. Состав обновлён.")

  defp seat_error(_), do: gettext("Не удалось записать участника. Проверьте расписание и состав.")

  defp participant_path(data, params, id, base) when is_binary(base) do
    RitmicaWeb.ScheduleDrawer.path(base, :visit, id, %{
      "parent_kind" => to_string(data.kind),
      "parent_session" => data.details.session.id,
      "parent_focus" => params["record_focus"]
    })
  end

  defp participant_path(data, params, id, nil) do
    context =
      Map.take(params, @journal_params)
      |> Map.put(
        "from_group",
        if(params["from"] in ["journal", "day-overview"], do: params["from"], else: "1")
      )
      |> Map.put("tab", "notes")
      |> then(fn ctx ->
        if data.kind == :personal,
          do:
            ctx |> Map.put("from_personal", "1") |> Map.merge(Map.take(params, ["series_dialog"])),
          else: ctx
      end)

    "/admin/organizations/#{data.org.id}/visits/#{id}?" <> URI.encode_query(context)
  end

  defp current_session(data, params, base, extra \\ %{})

  defp current_session(data, params, base, extra) when is_binary(base) do
    RitmicaWeb.ScheduleDrawer.path(
      base,
      data.kind,
      data.details.session.id,
      Map.merge(Map.take(params, ["record_focus"]), extra)
    )
  end

  defp current_session(data, params, nil, extra) do
    context = Map.take(params, ["from" | @journal_params])

    context =
      if data.kind == :personal,
        do: Map.merge(context, Map.take(params, ["series_dialog"])),
        else: context

    GroupsLive.session_path_for(
      data,
      data.details.session.id,
      Map.merge(context, extra)
    )
  end

  defp status(%{payment_hold: true, status: :confirmed}), do: :payment_hold
  defp status(%{status: :confirmed, attendance: attendance}), do: attendance
  defp status(%{status: other}), do: other

  defp label(:waiting), do: gettext("Ожидается")
  defp label(:acknowledged), do: gettext("Подтвердил")
  defp label(:arrived), do: gettext("Пришёл")
  defp label(:completed), do: gettext("Завершён")
  defp label(:cancelled), do: gettext("Отменён")
  defp label(:no_show), do: gettext("Неявка")
  defp label(:payment_hold), do: gettext("Ожидает оплаты")
  defp label(:rescheduled), do: gettext("Перенесён")

  defp refund_label("succeeded"), do: gettext("Возврат выполнен")
  defp refund_label("pending"), do: gettext("Возврат в обработке")
  defp refund_label("failed"), do: gettext("Возврат требует проверки")
  defp refund_label(_), do: gettext("Возврат ожидает проверки")
end
