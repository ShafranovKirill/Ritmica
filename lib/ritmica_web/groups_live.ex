defmodule RitmicaWeb.GroupsLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]

  alias Ritmica.{
    Access,
    Bookings,
    Catalog,
    Customers,
    Notes,
    Organizations,
    ShiftCancellations,
    Workplace
  }

  alias Ritmica.Scheduling.{Calendar, Groups, Journal, Recurrence, Visit}

  @journal_params ~w(day view performer staff service status payment_status color)

  def enabled?(%{enabled_blocks: blocks}), do: :group_classes in blocks
  def enabled?(_), do: false

  def manager?(%{role: role}), do: role in [:owner, :admin]
  def manager?(_), do: false

  def path(org, branch, params \\ %{}) do
    base = "/admin/organizations/#{org}/branches/#{branch}/groups"
    if map_size(params) == 0, do: base, else: base <> "?" <> URI.encode_query(params)
  end

  def session_path(org, branch, session, params \\ %{}),
    do: path(org, branch, Map.put(params, "session", session))

  def from_journal(org, branch, session, params),
    do:
      session_path(
        org,
        branch,
        session,
        Map.put(Map.take(params, @journal_params), "from", "journal")
      )

  def journal_path(data, params) do
    "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/journal?" <>
      URI.encode_query(Map.take(params, @journal_params))
  end

  attr(:sheet, :boolean, required: true)
  attr(:session, :boolean, default: false)
  attr(:focus, :string, default: nil)
  slot(:inner_block, required: true)

  defp group_frame(assigns) do
    ~H"""
    <dialog :if={@sheet} id="group-sheet" class={["work-sheet", @session && "group-session-modal"]} open phx-hook="GroupSheet"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
      data-return-focus={@focus} aria-labelledby="group-title">
      <div class="work-sheet-body admin-stack">{render_slot(@inner_block)}</div>
    </dialog>
    <div :if={!@sheet} class="admin-stack">{render_slot(@inner_block)}</div>
    """
  end

  defp focus_after_close(%{page: :create}), do: "group-create"

  defp focus_after_close(%{page: :session, details: details}),
    do: "group-session-#{details.session.id}"

  defp focus_after_close(_), do: nil

  @impl true
  def mount(_, session, socket) do
    peer = if connected?(socket), do: get_connect_info(socket, :peer_data)

    {:ok,
     assign(socket,
       browser: session["workplace_browser"],
       ip: peer && peer.address,
       data: nil,
       params: %{},
       notice: nil,
       next_notice: nil,
       draft: %{},
       preview: [],
       date_error: nil,
       key: Workplace.random_token(),
       search: "",
       matches: nil,
       selected: nil,
       challenge: nil,
       note: "",
       replacement: nil
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    socket =
      socket
      |> assign(
        params: params,
        notice: socket.assigns.next_notice,
        next_notice: nil,
        preview: [],
        date_error: nil,
        key: Workplace.random_token(),
        search: "",
        matches: nil,
        selected: nil,
        challenge: nil,
        note: "",
        replacement: nil
      )
      |> refresh()

    {:noreply, assign(socket, draft: defaults(socket.assigns.data))}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply,
     socket |> assign(matches: nil, selected: nil, search: "", challenge: nil) |> refresh()}
  end

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)

    if socket.assigns.data,
      do: {:noreply, command(event, params, socket)},
      else: {:noreply, socket}
  rescue
    DBConnection.ConnectionError ->
      {:noreply, assign(socket, notice: "Связь с сервером прервалась. Повторите действие.")}
  end

  defp refresh(%{assigns: %{actor: actor, work_token: token, params: params}} = socket) do
    case Workplace.authenticate(token, "staff") do
      {:ok, %{account_id: ^actor}} ->
        case load(actor, params) do
          {:ok, data} -> assign(socket, data: data)
          {:error, reason} -> assign(socket, data: nil, notice: message(reason))
        end

      _ ->
        socket |> assign(data: nil) |> redirect(to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, notice: "Не удалось загрузить занятия.")
  end

  defp load(actor, params) do
    org_id = id(params["org"])
    branch_id = id(params["branch"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{enabled_blocks: blocks} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <- :group_classes in blocks,
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         %{} = branch <- Enum.find(branches, &(&1.id == branch_id)) do
      today = branch.time_zone |> DateTime.now!() |> DateTime.to_date()
      day = parse_day(params["day"]) || today

      data = %{
        org: org,
        branch: branch,
        branches: branches,
        today: today,
        day: Date.beginning_of_week(day)
      }

      load_page(actor, data, params)
    else
      _ -> {:error, :not_found}
    end
  end

  defp load_page(actor, data, %{"session" => raw} = params) do
    with session_id when is_integer(session_id) <- id(raw),
         {:ok, details} <- Groups.session(actor, data.org.id, data.branch.id, session_id),
         {:ok, notes} <- Notes.session_notes(actor, data.org.id, session_id) do
      operation = operation(actor, data.org.id, session_id, id(params["operation"]))

      {:ok,
       Map.merge(data, %{page: :session, details: details, notes: notes, operation: operation})}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp load_page(actor, %{org: org, branch: branch} = data, params) do
    if manager?(org) do
      case params do
        %{"series" => raw} ->
          with series when is_integer(series) <- id(raw),
               {:ok, details} <- Groups.series(actor, org.id, branch.id, series),
               {:ok, lists} <- catalog(actor, data) do
            {:ok, Map.merge(data, Map.merge(lists, %{page: :series, details: details}))}
          else
            nil -> {:error, :not_found}
            error -> error
          end

        %{"create" => "1"} ->
          with {:ok, lists} <- catalog(actor, data),
               do: {:ok, Map.merge(data, Map.put(lists, :page, :create))}

        _ ->
          with {:ok, rows} <- Groups.list(actor, org.id, branch.id, data.day),
               do: {:ok, Map.merge(data, %{page: :list, rows: rows})}
      end
    else
      {:error, :forbidden}
    end
  end

  defp catalog(actor, data) do
    with {:ok, services} <- Catalog.branch_services(actor, data.org.id, data.branch.id),
         {:ok, people} <- Journal.performers(actor, data.org.id, data.branch.id),
         {:ok, offers} <- Catalog.list_offerings(actor, data.org.id, data.branch.id) do
      {:ok, %{services: services, people: people, offers: offers}}
    end
  end

  defp operation(actor, org, session, nil) do
    case ShiftCancellations.session_operation(actor, org, session) do
      {:ok, id} when is_integer(id) -> operation(actor, org, session, id)
      _ -> nil
    end
  end

  defp operation(actor, org, session, id) do
    case ShiftCancellations.progress(actor, org, id) do
      {:ok, %{cancellation: %{session_id: ^session}} = progress} -> progress
      _ -> nil
    end
  end

  defp command("period", params, %{assigns: %{data: %{page: :list} = data}} = socket) do
    branch = Enum.find(data.branches, &(&1.id == id(params["branch"]))) || data.branch

    push_patch(socket,
      to: path(data.org.id, branch.id, %{"day" => parse_day(params["day"]) || data.day})
    )
  end

  defp command(
         "create-branch",
         %{"branch" => raw},
         %{assigns: %{data: %{page: :create} = data}} = socket
       ) do
    case Enum.find(data.branches, &(&1.id == id(raw))) do
      %{id: branch} when branch != data.branch.id ->
        push_patch(socket, to: path(data.org.id, branch, %{"day" => data.day, "create" => "1"}))

      _ ->
        socket
    end
  end

  defp command("date-input", params, %{assigns: %{data: %{page: page} = data}} = socket)
       when page in [:create, :series] do
    draft = date_draft(Map.merge(socket.assigns.draft, params))
    {preview, error} = preview(data, draft)
    assign(socket, draft: draft, preview: preview, date_error: error)
  end

  defp command("date-row", %{"index" => index}, %{assigns: %{draft: draft}} = socket) do
    dates = draft["dates"] || []

    dates =
      cond do
        index == "add" and length(dates) < 104 -> dates ++ [""]
        is_integer(id(index)) and length(dates) > 1 -> List.delete_at(dates, id(index) - 1)
        true -> dates
      end

    command("date-input", Map.put(draft, "dates", dates), socket)
  end

  defp command(
         "save-dates",
         params,
         %{assigns: %{data: %{page: page} = data, actor: actor, key: key}} = socket
       )
       when page in [:create, :series] do
    socket = command("date-input", params, socket)
    draft = socket.assigns.draft
    service = service(data, draft)
    trainer = id(draft["trainer"])
    capacity = id(draft["capacity"])

    with nil <- socket.assigns.date_error,
         true <- Enum.any?(trainers(data, service), &(&1.id == trainer)),
         true <- is_integer(capacity) and capacity <= 2_147_483_647 do
      specs =
        Enum.map(
          socket.assigns.preview,
          &%{starts_at: &1, performer_id: trainer, capacity: capacity}
        )

      case page do
        :create ->
          name = String.trim(draft["name"] || "")

          if String.length(name) in 1..160 do
            case Groups.create(
                   actor,
                   data.org.id,
                   data.branch.id,
                   service,
                   %{name: name, sessions: specs},
                   key
                 ) do
              {:ok, [series]} -> open_series(socket, series, "Занятия созданы.")
              {:error, reason} -> assign(socket, date_error: error_text(reason, data.branch))
            end
          else
            assign(socket, date_error: "Укажите название длиной до 160 символов.")
          end

        :series ->
          case Groups.add(actor, data.org.id, data.details.series.id, specs, key) do
            {:ok, _} -> open_series(socket, data.details.series.id, "Даты добавлены.")
            {:error, reason} -> assign(socket, date_error: error_text(reason, data.branch))
          end
      end
    else
      false ->
        assign(socket,
          date_error: "Выберите назначенного тренера и укажите положительную вместимость."
        )

      _ ->
        socket
    end
  end

  defp command(
         "replace-preview",
         %{"session" => raw, "scope" => scope, "trainer" => value},
         %{assigns: %{data: %{page: :series, details: details} = data}} = socket
       ) do
    with %{session: session} <-
           Enum.find(details.dates, &(&1.session.id == id(raw) and upcoming?(&1.session))),
         trainer when not is_nil(trainer) <-
           Enum.find(trainers(data, details.series.service_id), &(&1.id == id(value))),
         true <- scope in ["one", "following"] do
      date = Calendar.local_date(session.starts_at, data.branch)
      selection = if scope == "following", do: {:from, date}, else: {:session, session.id}

      dates =
        Enum.filter(details.dates, fn %{session: row} ->
          upcoming?(row) and
            (row.id == session.id or
               (scope == "following" and
                  Date.compare(Calendar.local_date(row.starts_at, data.branch), date) != :lt))
        end)

      assign(socket,
        replacement: %{selection: selection, trainer: trainer, dates: dates},
        notice: nil
      )
    else
      _ ->
        assign(socket, replacement: nil, notice: "Выберите предстоящее занятие и нового тренера.")
    end
  end

  defp command("replace-dismiss", _, socket), do: assign(socket, replacement: nil)

  defp command(
         "replace-confirm",
         _,
         %{
           assigns: %{
             data: %{page: :series} = data,
             actor: actor,
             replacement: %{selection: selection, trainer: trainer, dates: dates}
           }
         } = socket
       ) do
    expected = Enum.map(dates, & &1.session.id)

    case Groups.replace(
           actor,
           data.org.id,
           data.details.series.id,
           {selection, expected},
           trainer.id
         ) do
      {:ok, _} ->
        assign(refresh(socket), replacement: nil, notice: "Тренер заменён.")

      {:error, reason} ->
        assign(socket, replacement: nil, notice: error_text(reason, data.branch))
    end
  end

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
            notice: "Участник записан."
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

      feedback(socket, result, "Отметка сохранена.")
    else
      _ -> assign(socket, notice: "Отметка недоступна. Откройте визит для просмотра.")
    end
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
            "Отмена участия",
            :studio
          )
        end)

      feedback(socket, result, "Участие отменено.")
    else
      _ -> assign(socket, notice: "Отмена недоступна. Откройте визит для просмотра.")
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

    socket = feedback(socket, result, "Заметка сохранена.")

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
        assign(socket, challenge: challenge, notice: "Код отправлен на рабочую почту.")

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
             %{data: %{operation: %{cancellation: row}} = data, challenge: challenge} = assigns
         } = socket
       )
       when row.status == :preview and not is_nil(challenge) do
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
      socket |> assign(challenge: nil, notice: "Отмена запущена.") |> refresh()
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
        |> assign(next_notice: notice)
        |> push_patch(to: current_session(data, params, %{"operation" => row.id}), replace: true)

      {:error, reason} ->
        assign(socket, notice: message(reason))
    end
  end

  defp recalculate(socket, reason),
    do:
      cancellation_preview(
        socket,
        reason,
        "Состав изменился. Проверьте новый расчёт и запросите новый код."
      )

  defp participant(%{assigns: %{data: %{page: :session, details: details}}}, raw) do
    Enum.find_value(details.participants, fn row ->
      if row.booking.id == id(raw), do: row.booking
    end)
  end

  defp participant(_, _), do: nil

  defp in_groups(data, actor, fun, lock \\ "FOR SHARE"),
    do: Access.run_in_block(actor, data.org.id, :member, :group_classes, fn _ -> fun.() end, lock)

  defp feedback(socket, {:ok, _}, text), do: assign(refresh(socket), notice: text)
  defp feedback(socket, {:error, reason}, _), do: assign(refresh(socket), notice: message(reason))

  defp seat_error(%{details: %{remaining: count}}) when count <= 0,
    do: "Мест нет. Состав обновлён."

  defp seat_error(_), do: "Не удалось записать участника. Проверьте расписание и состав."

  defp open_series(%{assigns: %{data: data}} = socket, series, notice) do
    socket
    |> assign(next_notice: notice)
    |> push_event("admin:saved", %{id: "group-dates"})
    |> push_patch(
      to: path(data.org.id, data.branch.id, %{"series" => series, "day" => data.day}),
      replace: true
    )
  end

  defp participant_path(data, params, id) do
    context =
      Map.take(params, @journal_params)
      |> Map.put("from_group", if(params["from"] == "journal", do: "journal", else: "1"))
      |> Map.put("tab", "notes")

    "/admin/organizations/#{data.org.id}/visits/#{id}?" <> URI.encode_query(context)
  end

  defp current_session(data, params, extra \\ %{}) do
    context = Map.take(params, ["from" | @journal_params])
    session_path(data.org.id, data.branch.id, data.details.session.id, Map.merge(context, extra))
  end

  defp defaults(%{page: page} = data) when page in [:create, :series] do
    last = if page == :series, do: List.last(data.details.dates)
    session = last && last.session
    day = if Date.compare(data.day, data.today) == :lt, do: data.today, else: data.day

    %{
      "mode" => "single",
      "day" => to_string(day),
      "dates" => [to_string(day)],
      "count" => "4",
      "interval" => "1",
      "capacity" => to_string((session && session.capacity) || 1),
      "trainer" => session && to_string(session.performer_id),
      "time" => if(session, do: local(session.starts_at, data.branch, "%H:%M"))
    }
  end

  defp defaults(_), do: %{}

  defp date_draft(params) do
    input =
      params
      |> Map.take(~w(name mode day time count interval capacity trainer service))
      |> Map.filter(fn {_, value} -> is_binary(value) and byte_size(value) <= 1_000 end)

    dates = params |> Map.get("dates", []) |> List.wrap() |> Enum.take(104)
    Map.put(input, "dates", dates)
  end

  defp preview(data, draft) do
    with {:ok, time} <- parse_time(draft["time"]),
         {:ok, starts} <- dates(data.branch, draft, time),
         true <- length(Enum.uniq(starts)) == length(starts) do
      {Enum.sort(starts, DateTime), nil}
    else
      false -> {[], "Укажите каждую дату один раз."}
      {:error, error} -> {[], error_text(error, data.branch)}
    end
  end

  defp dates(branch, %{"mode" => "weekly"} = input, time) do
    Recurrence.weekly(
      branch,
      parse_day(input["day"]),
      time,
      id(input["count"]),
      id(input["interval"])
    )
  end

  defp dates(branch, input, time) do
    days = if input["mode"] == "dates", do: input["dates"], else: [input["day"]]
    parsed = Enum.map(days, &parse_day/1)

    if parsed != [] and Enum.all?(parsed, & &1) do
      results = Enum.map(parsed, &{&1, Calendar.local_times(&1, time, branch)})

      case for {day, times} <- results, length(times) != 1, do: day do
        [] -> {:ok, Enum.flat_map(results, &elem(&1, 1))}
        errors -> {:error, {:ambiguous_or_missing_local_time, errors}}
      end
    else
      {:error, :invalid_dates}
    end
  end

  defp parse_day(raw) when is_binary(raw) do
    case Date.from_iso8601(raw) do
      {:ok, %Date{year: year} = day} when year in 1900..9800 -> day
      _ -> nil
    end
  end

  defp parse_day(_), do: nil

  defp parse_time(<<_::binary-size(5)>> = time), do: Time.from_iso8601(time <> ":00")
  defp parse_time(_), do: {:error, :invalid_time}

  defp service(%{page: :series, details: details}, _), do: details.series.service_id
  defp service(_, draft), do: id(draft["service"])

  defp trainers(data, service) do
    ids =
      MapSet.new(for offer <- data.offers, offer.service_id == service, do: offer.performer_id)

    Enum.filter(data.people, &MapSet.member?(ids, &1.id))
  end

  defp upcoming?(session),
    do:
      is_nil(session.cancelled_at) &&
        DateTime.compare(session.starts_at, DateTime.utc_now()) == :gt

  defp local(datetime, branch, format \\ "%d.%m.%Y %H:%M"),
    do: datetime |> DateTime.shift_zone!(branch.time_zone) |> Elixir.Calendar.strftime(format)

  defp error_text({:unavailable, dates}, branch) when is_list(dates),
    do:
      "Тренер недоступен или дата уже есть в серии: " <>
        Enum.map_join(dates, ", ", &local(&1, branch))

  defp error_text({:ambiguous_or_missing_local_time, dates}, _),
    do: "Выберите другое местное время для дат: " <> Enum.map_join(dates, ", ", &to_string/1)

  defp error_text(error, _), do: message(error)

  defp message(reason) when reason in [:not_found, :forbidden, :block_disabled],
    do: "Занятия недоступны."

  defp message(reason) when reason in [:invalid_time, :invalid_format],
    do: "Укажите время начала."

  defp message(:invalid_dates), do: "Заполните даты занятий."
  defp message(:invalid_recurrence), do: "Проверьте дату начала, интервал и число занятий."
  defp message(:invalid_reason), do: "Укажите причину отмены."
  defp message(:invalid_code), do: "Проверьте код или запросите новый."
  defp message(:invalid_transition), do: "Отмена уже началась или занятие закрыто."

  defp message(:stale_selection),
    do: "Даты изменились. Проверьте список и подтвердите замену заново."

  defp message({:stale, _}), do: "Визит изменился. Состав обновлён."
  defp message(:command_unavailable), do: "Действие недоступно в текущее время."
  defp message(%Ecto.Changeset{}), do: "Проверьте заполнение полей."
  defp message(_), do: "Не удалось выполнить действие. Проверьте данные и повторите."

  defp status(%{payment_hold: true, status: :confirmed}), do: :payment_hold
  defp status(%{status: :confirmed, attendance: attendance}), do: attendance
  defp status(%{status: other}), do: other

  defp label(:waiting), do: "Ожидается"
  defp label(:acknowledged), do: "Подтвердил"
  defp label(:arrived), do: "Пришёл"
  defp label(:completed), do: "Завершён"
  defp label(:cancelled), do: "Отменён"
  defp label(:no_show), do: "Неявка"
  defp label(:payment_hold), do: "Ожидает оплаты"
  defp label(:rescheduled), do: "Перенесён"

  defp refund_label("succeeded"), do: "Возврат выполнен"
  defp refund_label("pending"), do: "Возврат в обработке"
  defp refund_label("failed"), do: "Возврат требует проверки"
  defp refund_label(_), do: "Возврат ожидает проверки"
end
