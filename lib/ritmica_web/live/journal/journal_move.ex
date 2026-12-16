defmodule RitmicaWeb.JournalMove do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  import RitmicaWeb.WorkplaceScope, only: [authenticated?: 1, id_param: 1]

  alias Ritmica.{Access, Bookings, Scheduling, Workplace}
  alias Ritmica.Scheduling.{BookingEditor, Groups, Visit}

  @impl true
  def update(assigns, socket) do
    move =
      if socket.assigns[:params] == assigns.params &&
           socket.assigns[:organization] == assigns.organization &&
           socket.assigns[:performers] == assigns.performers,
         do: socket.assigns[:move]

    {:ok, socket |> assign(assigns) |> assign(move: move)}
  end

  @impl true
  def handle_event(
        "calendar-move",
        %{"id" => raw, "starts" => wall, "staff_id" => person} = payload,
        socket
      ) do
    with true <- authenticated?(socket),
         nil <- socket.assigns.move,
         {:ok, staff} <- id_param(person),
         true <- is_binary(wall) do
      move =
        case preview_drop(socket.assigns, raw, staff, wall, payload["space_id"]) do
          {:ok, proposal} -> proposal
          {:error, error} -> %{id: raw, error: error}
        end

      {:noreply, assign(socket, move: move)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel-move", _, socket), do: {:noreply, assign(socket, move: nil)}

  def handle_event("confirm-move", %{"key" => key}, socket) do
    with true <- authenticated?(socket),
         %{key: ^key} = move <- socket.assigns.move do
      %{actor: actor, organization: org} = socket.assigns

      case confirm(actor, org.id, move) do
        {:ok, %{id: id}} ->
          send(self(), {:journal_session_moved, id})
          {:noreply, assign(socket, move: nil)}

        {:ok, [id]} ->
          Phoenix.PubSub.broadcast(Ritmica.PubSub, Visit.topic(org.id, move.id), :visit_changed)
          send(self(), {:journal_moved, id})
          {:noreply, assign(socket, move: nil)}

        {:error, reason} ->
          send(self(), :visit_changed)
          {:noreply, assign(socket, move: %{id: move.id, error: error(reason)})}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp preview_drop(assigns, raw, performer, wall, space) do
    with {:ok, target} <- target_space(assigns, space) do
      case raw do
        "group-" <> id when is_integer(target) ->
          preview_group_drop(assigns, id, raw, performer, wall, target)

        "personal-window-" <> id when is_integer(target) ->
          preview_group_drop(assigns, id, raw, performer, wall, target)

        _ ->
          preview_booking_drop(assigns, raw, performer, wall, target)
      end
    else
      _ -> {:error, gettext("Выберите доступное пространство филиала.")}
    end
  end

  defp target_space(%{spaces_mode: true, spaces: spaces}, raw) do
    with {:ok, id} <- id_param(raw),
         true <- Enum.any?(spaces, &(&1.id == id)),
         do: {:ok, id}
  end

  defp target_space(_, nil), do: {:ok, nil}
  defp target_space(_, _), do: :error

  defp preview_group_drop(assigns, raw, event_id, performer, wall, space) do
    with {:ok, id} <- id_param(raw),
         %{series_kind: kind} <- Enum.find(assigns.groups, &(&1.session.id == id)) do
      preview_session(assigns, id, event_id, kind, performer, wall, space)
    else
      _ -> {:error, gettext("Занятие недоступно. Обновите журнал и повторите перенос.")}
    end
  end

  defp preview_booking_drop(assigns, raw, performer, wall, target) do
    with {:ok, id} <- id_param(raw),
         %{booking: source} <- Enum.find(assigns.rows, &(&1.booking.id == id)) do
      if is_integer(target) and is_integer(source.session_id) do
        preview_session(assigns, source.session_id, raw, :personal, performer, wall, target)
      else
        preview(assigns, id, performer, wall, target)
      end
    else
      _ -> {:error, gettext("Запись недоступна. Обновите журнал и повторите перенос.")}
    end
  end

  def preview(assigns, id, performer, wall, space \\ nil) do
    %{actor: actor, organization: org, branch: branch, rows: rows} = assigns

    with %{booking: source} <- Enum.find(rows, &(&1.booking.id == id)),
         {:ok, %{status: :confirmed, payment_hold: false, session_id: nil} = visit} <-
           Visit.get(actor, org.id, id),
         true <- visit.branch_id == branch.id and source.revision == visit.revision,
         true <- is_nil(space) or performer == visit.performer.id,
         %{} = target <- Enum.find(assigns.performers, &(&1.id == performer)),
         {:ok, start} <- drop_time(assigns, wall),
         true <-
           performer != visit.performer.id or DateTime.compare(start, visit.starts_at) != :eq or
             (is_integer(space) and space != visit.space_id),
         true <- is_nil(space) or DateTime.after?(start, DateTime.utc_now()),
         space_only? =
           performer == visit.performer.id and DateTime.compare(start, visit.starts_at) == :eq,
         {:ok, start} <- booking_start(assigns, visit, start, performer, space_only?),
         ctx = %{branch: branch, organization: org},
         row = RitmicaWeb.JournalEntryFields.space_row(ctx, visit, start, space || visit.space_id),
         {:ok, [row]} <- RitmicaWeb.JournalEntryFields.preview_space(ctx, [row], [id]) do
      {:ok,
       %{
         id: id,
         revision: visit.revision,
         key: Workplace.random_token(),
         customer: visit.customer.name,
         customer_id: visit.customer.id,
         space_only?: space_only?,
         service: visit.service,
         original: %{
           performer: visit.performer.name,
           time: interval(visit.starts_at, visit.ends_at, branch),
           room: visit.room
         },
         target: %{
           performer: target.name,
           time: interval(start, row.ends_at, branch),
           room: room(assigns, row.space_id, visit.room)
         },
         request: %{
           branch_id: branch.id,
           service_id: visit.service_id,
           performer_id: performer,
           starts_at: start,
           space_id: row.space_id,
           admin_space_required: true,
           comment: visit.comment
         }
       }}
    else
      {:error, {:space, message}} ->
        {:error, message}

      {:ambiguous, _, _} ->
        {:error, gettext("Это время встречается дважды. Выберите смещение в редакторе визита.")}

      _ ->
        {:error, gettext("Перенос недоступен. Проверьте свободное время и услуги сотрудника.")}
    end
  end

  defp booking_start(_, _, start, _, true), do: {:ok, start}

  defp booking_start(assigns, visit, start, performer, false) do
    %{actor: actor, organization: org, branch: branch} = assigns

    with {:ok, %{slots: slots}} <-
           Scheduling.reschedule_availability(
             actor,
             org.id,
             branch.id,
             visit.id,
             DateTime.to_date(start),
             performer
           ),
         %{starts_at: selected} <-
           Enum.find(slots, &(DateTime.compare(&1.starts_at, start) == :eq)) do
      {:ok, selected}
    end
  end

  defp preview_session(assigns, id, event_id, kind, performer, wall, space) do
    %{actor: actor, organization: org, branch: branch} = assigns

    with {:ok, details} <- Groups.session(actor, org.id, branch.id, id, kind),
         %{performer_id: ^performer, cancelled_at: nil, attendance_closed_at: nil} = session <-
           details.session,
         false <- details.closing?,
         {:ok, start} <- drop_time(assigns, wall),
         now = DateTime.utc_now(),
         true <- DateTime.after?(session.starts_at, now) and DateTime.after?(start, now),
         true <- space != session.space_id or DateTime.compare(start, session.starts_at) != :eq,
         finish =
           DateTime.add(
             start,
             DateTime.diff(session.ends_at, session.starts_at, :microsecond),
             :microsecond
           ),
         {:ok, ^space} <-
           Groups.preview_session(
             actor,
             org.id,
             branch.id,
             id,
             session.capacity,
             start,
             finish,
             space,
             kind
           ) do
      bookings =
        for %{booking: b} <- details.participants, b.status in [:confirmed, :completed], do: b

      {:ok,
       %{
         id: event_id,
         session_id: id,
         kind: kind,
         branch_id: branch.id,
         capacity: session.capacity,
         revision: Groups.session_revision(session, bookings),
         key: Workplace.random_token(),
         customer: nil,
         service: details.service,
         original: %{
           performer: details.trainer,
           time: interval(session.starts_at, session.ends_at, branch),
           room: session.room
         },
         target: %{
           performer: details.trainer,
           time: interval(start, finish, branch),
           room: room(assigns, space, nil)
         },
         starts_at: start,
         edits: %{ends_at: finish, space_id: space}
       }}
    else
      {:error, {:space, message}} -> {:error, message}
      _ -> {:error, gettext("Перенос недоступен. Проверьте расписание занятия и сотрудника.")}
    end
  end

  defp drop_time(assigns, wall) do
    with {:ok, naive} <- NaiveDateTime.from_iso8601(wall),
         day = NaiveDateTime.to_date(naive),
         true <-
           day in Date.range(
             assigns.period_start,
             Date.add(assigns.period_start, if(assigns.view == "week", do: 6, else: 0))
           ) do
      DateTime.from_naive(naive, assigns.branch.time_zone)
    end
  end

  defp room(assigns, id, fallback) do
    Enum.find_value(assigns[:spaces] || [], fallback, &if(&1.id == id, do: &1.name))
  end

  def confirm(actor, org, %{session_id: id} = move) do
    Groups.change_session(
      actor,
      org,
      move.branch_id,
      id,
      move.starts_at,
      move.capacity,
      move.revision,
      move.kind,
      move.edits
    )
  end

  def confirm(actor, org, move) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      if member.role in [:owner, :admin] do
        confirm_booking(actor, org, move)
      else
        {:error, :forbidden}
      end
    end)
  end

  defp confirm_booking(actor, org, %{space_only?: true} = move) do
    BookingEditor.update(
      actor,
      org,
      move.key,
      move.id,
      move.revision,
      move.customer_id,
      move.request
    )
  end

  defp confirm_booking(actor, org, move),
    do: Bookings.staff_reschedule(actor, org, move.key, move.id, move.revision, move.request)

  def error({:space, message}), do: message

  def error({:stale, _}),
    do: gettext("Запись изменилась. Проверьте её в журнале и повторите перенос.")

  def error(:stale_selection),
    do: gettext("Занятие изменилось. Проверьте его в журнале и повторите перенос.")

  def error({:unavailable, _}), do: gettext("Это время уже занято. Выберите другой интервал.")

  def error(:payment_adjustment_required),
    do: gettext("Условия оплаты изменятся. Выберите равнозначную запись.")

  def error(:payment_pending), do: gettext("Дождитесь сверки платежа и повторите перенос.")

  def error(_),
    do: gettext("Перенос не выполнен. Проверьте доступность времени и состояние записи.")

  defp interval(first, last, branch) do
    first = DateTime.shift_zone!(first, branch.time_zone)
    last = DateTime.shift_zone!(last, branch.time_zone)

    finish =
      if DateTime.to_date(first) == DateTime.to_date(last), do: "%H:%M", else: "%d.%m.%Y %H:%M"

    Calendar.strftime(first, "%d.%m.%Y %H:%M") <> "–" <> Calendar.strftime(last, finish)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}><RitmicaWeb.WorkplaceControls.dialog :if={@move} id="journal-move-confirm" data-booking={@move[:id]} class="journal-move-confirm" phx-hook="JournalMoveConfirm"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")} aria-labelledby="journal-move-title">
      <h2 id="journal-move-title">{if @move[:error], do: gettext("Не удалось перенести запись"), else: gettext("Перенести запись?")}</h2>
      <%= if @move[:error] do %>
        <p role="alert">{@move.error}</p>
      <% else %>
        <p>{Enum.join(Enum.reject([@move.customer, @move.service], &(&1 in [nil, ""])), " · ")}</p>
        <dl>
          <div :for={{label, value} <- [{gettext("Было"), @move.original}, {gettext("Станет"), @move.target}]}>
            <dt>{label}</dt><dd><strong>{value.time}</strong><span>{value.performer}</span><span :if={value.room}>{value.room}</span></dd>
          </div>
        </dl>
      <% end %>
      <footer>
        <SaladUI.Button.button id="journal-move-cancel" autofocus class="work-button work-outline" type="button" phx-target={@myself} phx-click="cancel-move">{if @move[:error], do: gettext("Закрыть"), else: gettext("Отмена")}</SaladUI.Button.button>
        <SaladUI.Button.button :if={!@move[:error]} class="work-button work-primary" type="button" phx-target={@myself} phx-click="confirm-move" phx-value-key={@move.key} phx-disable-with={gettext("Переносим…")}>{gettext("Перенести")}</SaladUI.Button.button>
      </footer>
    </RitmicaWeb.WorkplaceControls.dialog></div>
    """
  end
end
