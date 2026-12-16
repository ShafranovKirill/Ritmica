defmodule RitmicaWeb.JournalEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.JournalEntryFields

  alias Ritmica.{Bookings, Notes, Scheduling, Workplace}

  alias Ritmica.Scheduling.{BookingEditor, BookingSeries, Calendar, Recurrence, Visit}

  @attendance %{"waiting" => :waiting, "acknowledged" => :acknowledged, "arrived" => :arrived}

  @impl true
  def update(assigns, socket) do
    requested_action = assigns[:initial]

    reset? =
      !Map.has_key?(socket.assigns, :context) ||
        socket.assigns.context.editor_access != assigns.context.editor_access ||
        socket.assigns[:initial] != requested_action

    socket = assign(socket, assigns)

    stale_action? =
      assigns.kind == :visit && socket.assigns[:mode] != nil &&
        socket.assigns.mode not in actions(assigns.context)

    initial =
      cond do
        assigns.kind == :notes -> "note"
        requested_action in actions(assigns.context) -> requested_action
        true -> nil
      end

    {:ok, if(reset? || stale_action?, do: reset(socket, initial), else: socket)}
  end

  @impl true
  def handle_event(event, params, socket) do
    context = socket.assigns.context

    case Workplace.authenticate(context.work_token, context.purpose) do
      {:ok, %{account_id: actor}} when actor == context.actor ->
        {:noreply, dispatch(event, params, socket)}

      _ ->
        send(self(), :workplace_access_changed)
        {:noreply, socket}
    end
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       assign(socket,
         error: gettext("Ответ сервера потерян. Повторите отправку с теми же данными.")
       )}
  end

  defp dispatch("action", %{"mode" => mode}, socket) do
    if mode in actions(socket.assigns.context) and mode != socket.assigns.mode,
      do: reset(socket, mode),
      else: socket
  end

  defp dispatch("dismiss", _, socket), do: reset(socket, nil)

  defp dispatch("edit", %{"entry" => attrs}, socket) when is_map(attrs) do
    socket
    |> assign(
      form: Map.merge(Map.take(socket.assigns.form, ["space_id"]), attrs),
      preview: if(socket.assigns.mode in ["correct", "repeat"], do: socket.assigns.preview),
      error: nil
    )
    |> load_choices()
  end

  defp dispatch("preview", _, socket) do
    attrs = socket.assigns.form
    socket = assign(socket, preview: nil, error: nil)
    %{mode: mode, context: ctx, revision: revision} = socket.assigns

    result =
      case mode do
        "repeat" ->
          repeat_preview(ctx, attrs)

        "correct" ->
          Bookings.preview_correction(
            ctx.actor,
            ctx.organization.id,
            ctx.visit.id,
            revision,
            correction_target(ctx.visit)
          )

        _ ->
          {:error, :invalid_input}
      end

    case result do
      {:ok, preview} -> assign(socket, preview: preview)
      {:error, reason} -> assign(socket, error: error_message(reason, ctx.branch))
    end
  end

  defp dispatch("save", %{"entry" => attrs, "key" => key}, socket)
       when is_map(attrs) and is_binary(key) do
    %{mode: mode, context: ctx, preview: preview, revision: revision} = socket.assigns

    if key == socket.assigns.key && (mode == "note" or mode in actions(ctx)) do
      attrs = Map.merge(Map.take(socket.assigns.form, ["space_id"]), attrs)

      case execute(mode, attrs, ctx, revision, key, preview) do
        {:ok, id, notice} ->
          if ctx.visit && mode != "correct" do
            Phoenix.PubSub.broadcast(
              Ritmica.PubSub,
              Visit.topic(ctx.organization.id, ctx.visit.id),
              :visit_changed
            )
          end

          send(self(), {:journal_saved, id})
          socket |> reset(if(mode == "note", do: mode)) |> assign(notice: notice)

        {:error, reason} ->
          socket
          |> assign(form: attrs, error: error_message(reason, ctx.branch))
          |> load_choices()
      end
    else
      assign(socket, error: gettext("Действие недоступно. Обновите карточку визита."))
    end
  end

  defp dispatch(_, _, socket), do: socket

  defp reset(socket, mode) do
    ctx = socket.assigns.context
    visit = ctx.visit

    local = local_input(visit.starts_at, ctx.branch)
    {day, starts} = parse_local(local, ctx.day)
    day = if mode == "repeat", do: Date.add(day, 7), else: day
    spaces = if mode in ["move", "repeat"], do: spaces(ctx), else: []

    default_space =
      case Ritmica.Spaces.Availability.compatible(spaces, visit.service_id) do
        [space] -> space.id
        _ -> nil
      end

    selected_space = visit.space_id || default_space

    form = %{
      "day" => Date.to_iso8601(day),
      "time" => Time.to_iso8601(starts, :extended) |> String.slice(0, 5),
      "end" => Time.to_iso8601(Time.add(starts, 30, :minute), :extended) |> String.slice(0, 5),
      "performer" => to_string(visit.performer.id),
      "service" => if(visit, do: to_string(visit.service_id)),
      "space_id" => selected_space && to_string(selected_space),
      "count" => "2",
      "every" => "1",
      "attendance" => if(visit, do: to_string(visit.attendance)),
      "initiative" => "studio"
    }

    socket
    |> assign(
      mode: mode,
      form: form,
      key: Workplace.random_token(),
      revision: visit && visit.revision,
      error: nil,
      notice: nil,
      slots: [],
      spaces: spaces,
      preview: nil,
      notes: [],
      choice_error: nil
    )
    |> load_choices()
  end

  defp load_choices(%{assigns: %{mode: "note", context: ctx}} = socket) do
    case Notes.booking_notes(ctx.actor, ctx.organization.id, ctx.visit.id) do
      {:ok, notes} -> assign(socket, notes: notes)
      {:error, _} -> assign(socket, choice_error: gettext("Не удалось загрузить заметки."))
    end
  end

  defp load_choices(%{assigns: %{mode: mode, context: ctx, form: form}} = socket)
       when mode == "move" do
    slots =
      with {:ok, day} <- date(form["day"]),
           {:ok, staff} <- positive_id(form["performer"]),
           {:ok, service} <- service_id(ctx, form),
           {:ok, %{slots: slots}} <- available_slots(ctx, day, staff, service) do
        slots
      else
        _ -> []
      end

    assign(socket, slots: slots, choice_error: nil)
  end

  defp load_choices(socket), do: socket

  defp available_slots(%{visit: %{id: id}} = ctx, day, staff, _service),
    do:
      Scheduling.reschedule_availability(
        ctx.actor,
        ctx.organization.id,
        ctx.branch.id,
        id,
        day,
        staff
      )

  defp execute("move", form, ctx, revision, key, _) do
    visit = ctx.visit

    with {:ok, request} <- request(ctx, form) do
      if same_slot?(visit, request) do
        if is_integer(request.space_id) && visit.space_id != request.space_id do
          booking_result(
            BookingEditor.update(
              ctx.actor,
              ctx.organization.id,
              key,
              visit.id,
              revision,
              visit.customer.id,
              request
            )
          )
        else
          {:error, :same_slot}
        end
      else
        booking_result(
          Bookings.staff_reschedule(
            ctx.actor,
            ctx.organization.id,
            key,
            visit.id,
            revision,
            request
          )
        )
      end
    end
  end

  defp execute("repeat", form, ctx, _, key, preview) do
    selection = repeat_selection(form)

    with %{selection: ^selection, rows: rows} <- preview,
         true <- Enum.all?(rows, &(&1.free? && !&1.space_error)) do
      visit = ctx.visit

      request = %{
        branch_id: ctx.branch.id,
        service_id: visit.service_id,
        performer_id: visit.performer.id,
        space_id: space_id(form["space_id"]),
        duration_minutes: visit.duration_minutes,
        buffer_after_minutes: visit.buffer_after_minutes,
        comment: visit.comment
      }

      requests =
        Enum.map(rows, &BookingSeries.request_for_start(ctx.branch, request, form, &1.start))

      case BookingEditor.create(ctx.actor, ctx.organization.id, key, visit.customer.id, requests) do
        {:ok, ids} ->
          {:ok, nil, gettext("Создано повторных записей: %{count}.", count: length(ids))}

        error ->
          error
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :preview_required}
    end
  end

  defp execute("attendance", form, ctx, revision, key, _) do
    with {:ok, value} <- Map.fetch(@attendance, form["attendance"]),
         {:ok, _} <-
           Visit.mark_attendance(
             ctx.actor,
             ctx.organization.id,
             ctx.visit.id,
             revision,
             key,
             value
           ) do
      {:ok, nil, gettext("Отметка сохранена.")}
    else
      :error -> {:error, :invalid_input}
      error -> error
    end
  end

  defp execute(mode, form, ctx, revision, key, _)
       when mode in ["cancel", "complete", "no-show"] do
    {status, initiative, reason} =
      case mode do
        "cancel" ->
          {:cancelled, if(form["initiative"] == "customer", do: :customer, else: :studio),
           form["reason"]}

        "complete" ->
          {:completed, :studio, gettext("Услуга оказана")}

        "no-show" ->
          {:no_show, :studio, form["reason"]}
      end

    with {:ok, [_]} <-
           Bookings.staff_transition(
             ctx.actor,
             ctx.organization.id,
             key,
             ctx.visit.id,
             revision,
             status,
             reason,
             initiative
           ) do
      {:ok, nil, gettext("Результат сохранён.")}
    end
  end

  defp execute("correct", form, ctx, revision, key, %{target: target, token: token}) do
    with {:ok, _} <-
           Bookings.correct(
             ctx.actor,
             ctx.organization.id,
             ctx.visit.id,
             revision,
             target,
             form["reason"],
             key,
             token
           ) do
      {:ok, nil, gettext("Результат исправлен.")}
    end
  end

  defp execute("note", form, ctx, _, key, _) do
    with {:ok, _} <-
           Notes.create_booking_note(
             ctx.actor,
             ctx.organization.id,
             ctx.visit.id,
             form["body"],
             key
           ) do
      {:ok, nil, gettext("Заметка добавлена.")}
    end
  end

  defp execute(_, _, _, _, _, _), do: {:error, :invalid_input}

  defp same_slot?(visit, request) do
    visit.performer.id == request.performer_id &&
      DateTime.compare(visit.starts_at, request.starts_at) == :eq
  end

  defp move_space_row(ctx, form) do
    case request(ctx, form) do
      {:ok, request} -> space_row(ctx, ctx.visit, request.starts_at, request.space_id)
      _ -> nil
    end
  end

  defp booking_result({:ok, [id]}), do: {:ok, id, nil}
  defp booking_result(error), do: error

  defp repeat_preview(ctx, form) do
    with {:ok, recurrence} <- recurrence(form),
         {:ok, starts} <-
           Recurrence.weekly(
             ctx.branch,
             recurrence.first_day,
             recurrence.time,
             recurrence.count,
             recurrence.every_weeks
           ) do
      visit = ctx.visit

      rows =
        for start <- starts do
          day = Calendar.local_date(start, ctx.branch)

          result =
            Scheduling.availability(
              ctx.actor,
              ctx.organization.id,
              ctx.branch.id,
              visit.service_id,
              day,
              visit.performer.id
            )

          free? =
            case result do
              {:ok, %{slots: slots}} ->
                Enum.any?(slots, &(DateTime.compare(&1.starts_at, start) == :eq))

              _ ->
                false
            end

          %{start: start, free?: free?}
        end

      space_rows =
        Enum.map(starts, fn start ->
          row = space_row(ctx, visit, start, space_id(form["space_id"]))
          BookingSeries.request_for_start(ctx.branch, row, form, start)
        end)

      case report_spaces(ctx, space_rows) do
        {:ok, report} ->
          rows = Enum.zip_with(rows, report, &Map.put(&1, :space_error, &2.error))
          {:ok, %{selection: repeat_selection(form), rows: rows}}

        {:error, _} = error ->
          error
      end
    end
  end

  defp repeat_selection(form) do
    Map.filter(form, fn {key, value} ->
      key in ["day", "time", "count", "every", "space_id"] ||
        (String.starts_with?(key, "series_space_") && value not in [nil, ""])
    end)
  end

  defp recurrence(form) do
    with {:ok, first_day} <- date(form["day"]),
         {:ok, time} <- time(form["time"]),
         {:ok, count} <- positive_id(form["count"]),
         {:ok, every} <- positive_id(form["every"]),
         true <- count <= 104 && every <= 52 do
      {:ok, %{first_day: first_day, time: time, count: count, every_weeks: every}}
    else
      _ -> {:error, :invalid_recurrence}
    end
  end

  defp submit_label("move"), do: gettext("Подтвердить перенос")
  defp submit_label("cancel"), do: gettext("Подтвердить отмену")
  defp submit_label("complete"), do: gettext("Подтвердить завершение")
  defp submit_label("no-show"), do: gettext("Подтвердить неявку")
  defp submit_label("repeat"), do: gettext("Создать повторения")
  defp submit_label("correct"), do: gettext("Подтвердить исправление")
  defp submit_label("note"), do: gettext("Добавить заметку")
  defp submit_label(_), do: gettext("Сохранить отметку")

  defp money(minor), do: :erlang.float_to_binary(minor / 100, decimals: 2)

  defp action_label("attendance"), do: gettext("Отметить посещение")
  defp action_label("move"), do: gettext("Перенести")
  defp action_label("cancel"), do: gettext("Отменить визит")
  defp action_label("repeat"), do: gettext("Повторить запись")
  defp action_label("complete"), do: gettext("Завершить визит")
  defp action_label("no-show"), do: gettext("Не пришёл")
  defp action_label("correct"), do: gettext("Исправить результат")

  defp actions(%{organization: org} = context) do
    Enum.filter(visit_actions(context), fn mode ->
      permission =
        case mode do
          "move" -> :reschedule
          "repeat" -> :book
          "attendance" -> :attendance
          _ -> :transition
        end

      Ritmica.Permissions.available?(org, permission)
    end)
  end

  defp visit_actions(%{visit: %{can_edit_comment: true} = visit}) do
    ["cancel"] ++
      if(is_nil(visit.session_id), do: ["move", "repeat"], else: []) ++
      if(DateTime.before?(DateTime.utc_now(), visit.ends_at),
        do: ["attendance"],
        else: ["complete"]
      ) ++
      if(DateTime.before?(DateTime.utc_now(), visit.starts_at), do: [], else: ["no-show"])
  end

  defp visit_actions(%{visit: %{status: status}, organization: %{role: role}})
       when status in [:completed, :no_show] and role in [:owner, :admin],
       do: ["correct"]

  defp visit_actions(_), do: []

  defp correction_target(%{status: :completed}), do: :no_show

  defp correction_target(visit),
    do: if(DateTime.before?(DateTime.utc_now(), visit.ends_at), do: :confirmed, else: :completed)
end
