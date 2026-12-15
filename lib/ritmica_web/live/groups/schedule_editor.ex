defmodule RitmicaWeb.GroupsLive.ScheduleEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1]
  import RitmicaWeb.GroupsLive.Workspace, only: [creation: 4, error_text: 2, trainers: 2]

  alias Ritmica.{Customers, Organizations, Permissions, Workplace}
  alias RitmicaWeb.GroupsLive
  alias Ritmica.Scheduling.{Calendar, Groups}

  @weekdays ~w(Пн Вт Ср Чт Пт Сб Вс)
  @max_rows 30
  @max_occurrences 104

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if Map.has_key?(socket.assigns, :draft) do
      {:ok, socket}
    else
      catalog = load_catalog(assigns)
      {draft, rows, weekday} = defaults(assigns, catalog)
      customers = copy_customers(assigns)

      {:ok,
       assign(socket,
         draft: draft,
         catalog: catalog,
         rows: rows,
         next_id: map_size(rows) + 1,
         original_period: {draft["first"], draft["last"]},
         source_revision: if(assigns[:source], do: assigns.source.revision),
         weekdays: Enum.with_index(@weekdays, 1),
         weekday: weekday,
         matches: [],
         customers: customers,
         booking_search: customer_required?(assigns) && customers == [],
         customer_error: nil,
         comment: draft["comment"] != "",
         error: nil,
         conflict_dates: [],
         exclusions: [],
         key: Workplace.random_token()
       )}
    end
  end

  defp copy_customers(%{kind: :personal, action: "copy", source: %{dates: dates}} = assigns) do
    with true <- customer_access?(assigns.org),
         [%{guest: %{customer_id: id, confirmed?: true}} | _] <- dates,
         true <-
           Enum.all?(dates, fn row ->
             match?(
               %{session: %{cancelled_at: nil}, guest: %{customer_id: ^id, confirmed?: true}},
               row
             )
           end),
         {:ok, customer} <- Customers.get(assigns.actor, assigns.org.id, id) do
      [customer]
    else
      _ -> []
    end
  end

  defp copy_customers(_), do: []

  defp customer_access?(org),
    do: Permissions.available?(org, :customers) && Permissions.available?(org, :book)

  defp customer_required?(assigns), do: assigns[:kind] == :personal && assigns[:action] != "edit"

  defp defaults(
         %{source: %{series: series, dates: dates} = source, action: action} = assigns,
         catalog
       )
       when action in ["copy", "edit"] do
    time_zone = assigns.branch.time_zone

    entries =
      for %{session: session} <- dates, is_nil(session.cancelled_at) do
        start = DateTime.shift_zone!(session.starts_at, time_zone)
        finish = DateTime.shift_zone!(session.ends_at, time_zone)

        {DateTime.to_date(start),
         %{
           "kind" => "session",
           "trainer" => to_string(session.performer_id),
           "start" => Elixir.Calendar.strftime(start, "%H:%M"),
           "end" => Elixir.Calendar.strftime(finish, "%H:%M"),
           "capacity" => to_string(session.capacity),
           "room" => session.room || "",
           "public_booking_mode" => session.public_booking_mode
         }}
      end

    break_entries =
      for rule <- source.breaks do
        {rule.day,
         %{
           "kind" => "break",
           "trainer" => to_string(rule.performer_id),
           "start" => Elixir.Calendar.strftime(rule.starts_at, "%H:%M"),
           "end" => Elixir.Calendar.strftime(rule.ends_at, "%H:%M"),
           "capacity" => "",
           "room" => ""
         }}
      end

    entries = entries ++ break_entries

    {first, last} =
      case Enum.map(entries, &elem(&1, 0)) do
        [] -> {assigns.day, assigns.day}
        days -> {Enum.min(days, Date), Enum.max(days, Date)}
      end

    offset =
      if action == "copy" && Date.before?(first, assigns.day),
        do: 7 * ceil(Date.diff(assigns.day, first) / 7),
        else: 0

    first = Date.add(first, offset)
    last = Date.add(last, offset)

    rows =
      entries
      |> Enum.group_by(
        fn {day, row} -> Map.put(row, "weekday", Date.day_of_week(day)) end,
        fn {day, _} -> Date.add(day, offset) end
      )
      |> Enum.sort_by(fn {row, _} -> {row["weekday"], row["start"], row["trainer"]} end)
      |> Enum.with_index(1)
      |> Map.new(fn {{row, dates}, index} ->
        {to_string(index), Map.put(row, "original_dates", dates)}
      end)

    draft = initial_draft(first, last)
    service = chosen_service(catalog, %{"service" => to_string(series.service_id)})

    draft = %{
      draft
      | "service" => to_string(series.service_id),
        "category" => service && to_string(service.category_id),
        "comment" => series.comment || ""
    }

    {draft, rows, Date.day_of_week(first)}
  end

  defp defaults(assigns, catalog) do
    start = start_value(assigns)
    date = NaiveDateTime.to_date(start)
    weekday = Date.day_of_week(date)

    service =
      chosen_service(catalog, %{"service" => assigns.params["group_service"]}) ||
        only_service(catalog, nil)

    draft = %{
      initial_draft(date, date)
      | "category" => service && to_string(service.category_id),
        "service" => service && to_string(service.id)
    }

    row = %{
      "weekday" => weekday,
      "kind" => "session",
      "trainer" => assigns.params["staff_id"],
      "start" => Elixir.Calendar.strftime(NaiveDateTime.to_time(start), "%H:%M"),
      "end" => "",
      "capacity" => if(service, do: to_string(service.capacity), else: ""),
      "room" => ""
    }

    row = Map.put(row, "end", suggested_end(catalog, draft, row) || "")
    {draft, %{"1" => row}, weekday}
  end

  defp initial_draft(first, last) do
    %{
      "category" => nil,
      "service" => nil,
      "first" => to_string(first),
      "last" => to_string(last),
      "comment" => "",
      "query" => "",
      "customer_query" => "",
      "allow_extension" => "false"
    }
  end

  defp load_catalog(%{actor: actor, org: org, branch: branch} = assigns) do
    case creation(actor, org, branch, Map.get(assigns, :kind, :group)) do
      {:ok, catalog} -> catalog
      _ -> nil
    end
  end

  defp start_value(%{params: params, day: day}) do
    case NaiveDateTime.from_iso8601(params["starts"] || "") do
      {:ok, start} -> start
      _ -> NaiveDateTime.new!(day, ~T[10:00:00])
    end
  end

  @impl true
  def handle_event(event, params, socket) do
    case current_org(socket.assigns) do
      {:ok, org} ->
        socket = assign(socket, org: org)

        if customer_access?(org) do
          command(event, params, socket)
        else
          selected? = socket.assigns.customers != []
          socket = assign(socket, customers: [], matches: [])

          if selected? && event == "save",
            do:
              {:noreply,
               assign(socket,
                 error:
                   gettext("Доступ к клиенту изменился. Проверьте расписание перед сохранением.")
               )},
            else: command(event, params, socket)
        end

      _ ->
        {:noreply,
         assign(socket,
           catalog: nil,
           matches: [],
           customers: [],
           error: gettext("Доступ к расписанию изменился. Откройте страницу заново.")
         )}
    end
  end

  defp current_org(a) do
    with {:ok, %{account_id: account}} when account == a.actor <-
           Workplace.authenticate(a.work_token, "staff"),
         {:ok, orgs} <- Organizations.list_for_account(a.actor),
         %{} = org <- Enum.find(orgs, &(&1.id == a.org.id)),
         true <- editor_access?(org, a) do
      {:ok, org}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp editor_access?(org, a) do
    kind = Map.get(a, :kind, :group)

    if customer_required?(a),
      do: GroupsLive.can_create_schedule?(org, kind),
      else: GroupsLive.can_schedule?(org, kind)
  end

  defp command("input", params, socket) do
    socket = update_draft(socket, params)

    socket =
      if params["_target"] == ["customer_query"], do: search_customers(socket), else: socket

    {:noreply, socket}
  end

  defp command("week", %{"day" => day}, socket) do
    if id(day) in 1..7, do: {:noreply, assign(socket, weekday: id(day))}, else: {:noreply, socket}
  end

  defp command("add-row", _, socket) do
    a = socket.assigns

    row = %{
      "weekday" => a.weekday,
      "kind" => "session",
      "trainer" => nil,
      "start" => "",
      "end" => "",
      "capacity" => a.draft["service"] && capacity(a.catalog, a.draft["service"]),
      "room" => ""
    }

    {:noreply, append_rows(socket, [row])}
  end

  defp command("copy-row", %{"row" => key}, socket) do
    case socket.assigns.rows[key] do
      nil -> {:noreply, socket}
      row -> {:noreply, append_rows(socket, [Map.delete(row, "original_dates")])}
    end
  end

  defp command("copy-day", %{"day" => raw}, socket) do
    %{weekday: from, rows: rows} = socket.assigns
    to = id(raw)

    entries =
      for {_, row} <- ordered_rows(rows, from),
          do: row |> Map.put("weekday", to) |> Map.delete("original_dates")

    if to in 1..7 and to != from and entries != [] do
      {:noreply, socket |> append_rows(entries) |> assign(weekday: to)}
    else
      {:noreply, socket}
    end
  end

  defp command("remove-row", %{"row" => key}, socket),
    do: {:noreply, update(socket, :rows, &Map.delete(&1, key))}

  defp command("comment", _, socket), do: {:noreply, update(socket, :comment, &(!&1))}

  defp command("customer-search", _, socket) do
    {:noreply, update(socket, :booking_search, &(!&1))}
  end

  defp command("customer-add", %{"id" => raw}, socket) do
    a = socket.assigns
    customer = Enum.find(a.matches, &(&1.id == id(raw)))

    if customer && length(a.customers) < if(a[:kind] == :personal, do: 1, else: 30) &&
         !Enum.any?(a.customers, &(&1.id == customer.id)),
       do: {:noreply, assign(socket, customers: a.customers ++ [customer], customer_error: nil)},
       else: {:noreply, socket}
  end

  defp command("customer-remove", %{"id" => raw}, socket),
    do: {:noreply, update(socket, :customers, &Enum.reject(&1, fn c -> c.id == id(raw) end))}

  defp command("exclude", %{"day" => day}, socket) do
    case Date.from_iso8601(day) do
      {:ok, value} ->
        if value in socket.assigns.conflict_dates do
          {:noreply,
           socket
           |> update(:exclusions, &Enum.uniq([value | &1]))
           |> update(:conflict_dates, &List.delete(&1, value))}
        else
          {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  defp command("restore", %{"day" => day}, socket) do
    {:noreply, update(socket, :exclusions, &Enum.reject(&1, fn d -> to_string(d) == day end))}
  end

  defp command("save", params, socket) do
    socket = update_draft(socket, params)
    a = socket.assigns

    with {:ok, catalog} <- creation(a.actor, a.org, a.branch, Map.get(a, :kind, :group)),
         %{id: service} = chosen <- chosen_service(catalog, a.draft),
         :ok <- validate_customer(a),
         {:ok, sessions, breaks} <- occurrences(a, catalog, service),
         attrs = %{
           name: chosen.name,
           kind: Map.get(a, :kind, :group),
           comment: if(a.comment, do: String.trim(a.draft["comment"])),
           sessions: sessions,
           breaks: breaks,
           customers: Enum.map(a.customers, & &1.id)
         },
         {:ok, [series]} <- save_schedule(a, service, attrs) do
      first = Enum.min_by(sessions, & &1.starts_at, DateTime)
      date = Calendar.local_date(first.starts_at, a.branch)

      message =
        if a[:action] == "edit", do: :group_schedule_updated, else: :group_schedule_created

      send(self(), {message, series, date, length(sessions)})

      socket =
        if a[:kind] == :personal && a[:action] == "edit",
          do: push_event(socket, "admin:saved", %{id: "group-series-form"}),
          else: socket

      {:noreply, assign(socket, error: nil, customer_error: nil, conflict_dates: [])}
    else
      reason -> {:noreply, show_error(socket, reason)}
    end
  end

  defp command(_, _, socket), do: {:noreply, socket}

  defp validate_customer(a) do
    if customer_required?(a) && length(a.customers) != 1,
      do: {:error, :customer_required},
      else: :ok
  end

  defp save_schedule(%{action: "edit", source: source} = a, service, attrs),
    do:
      Groups.edit(
        a.actor,
        a.org.id,
        a.branch.id,
        source.series.id,
        service,
        attrs,
        a.source_revision,
        a.key
      )

  defp save_schedule(a, service, attrs),
    do: Groups.create(a.actor, a.org.id, a.branch.id, service, attrs, a.key)

  defp update_draft(socket, params) do
    a = socket.assigns

    draft =
      params
      |> Map.take(~w(category service first last comment query customer_query allow_extension))
      |> Enum.filter(fn {_, value} -> is_binary(value) and byte_size(value) <= 4_000 end)
      |> then(&Map.merge(a.draft, Map.new(&1)))

    draft =
      if params["_target"] == ["category"] and draft["category"] not in [nil, ""] do
        case chosen_service(a.catalog, draft) do
          %{category_id: category} when is_integer(category) ->
            if to_string(category) == draft["category"],
              do: draft,
              else: Map.put(draft, "service", nil)

          _ ->
            draft
        end
      else
        draft
      end

    draft =
      if params["_target"] == ["category"] && !draft["service"] do
        case only_service(a.catalog, draft["category"]) do
          %{id: service} -> Map.put(draft, "service", to_string(service))
          nil -> draft
        end
      else
        draft
      end

    allowed = ~w(kind trainer start end capacity room)

    row_params = if is_map(params["rows"]), do: params["rows"], else: %{}

    rows =
      Enum.reduce(a.rows, %{}, fn {key, row}, acc ->
        fields = if is_map(row_params[key]), do: row_params[key], else: %{}

        values =
          for {field, value} <- fields,
              field in allowed,
              is_binary(value),
              byte_size(value) <= 640,
              into: %{},
              do: {field, value}

        row = Map.merge(row, values)

        row =
          if draft["service"] && draft["service"] != a.draft["service"] do
            row
            |> Map.put("capacity", capacity(a.catalog, draft["service"]))
            |> Map.put("end", suggested_end(a.catalog, draft, row) || "")
          else
            case {params["_target"], row["kind"]} do
              {["rows", ^key, field], "session"} when field in ["start", "trainer"] ->
                Map.put(row, "end", suggested_end(a.catalog, draft, row) || row["end"])

              _ ->
                row
            end
          end

        Map.put(acc, key, row)
      end)

    assign(socket, draft: draft, rows: rows)
  end

  defp available_categories(catalog) do
    ids = MapSet.new(catalog.services, & &1.category_id)
    Enum.filter(catalog.categories, &MapSet.member?(ids, &1.id))
  end

  defp category_services(catalog, category) do
    if category in [nil, ""],
      do: catalog.services,
      else: Enum.filter(catalog.services, &(&1.category_id == id(category)))
  end

  defp only_service(nil, _), do: nil

  defp only_service(catalog, category) do
    case category_services(catalog, category) do
      [service] -> service
      _ -> nil
    end
  end

  defp kind_options(org) do
    [{gettext("Занятие"), "session"}] ++
      if Permissions.available?(org, :edit_schedule),
        do: [{gettext("Перерыв"), "break"}],
        else: []
  end

  defp row_trainers(catalog, %{"service" => service}, %{"kind" => "session"})
       when service not in [nil, ""],
       do: trainers(catalog, id(service))

  defp row_trainers(catalog, _, _), do: catalog.people

  defp capacity(catalog, value) do
    service = chosen_service(catalog, %{"service" => value})
    to_string((service && service.capacity) || 1)
  end

  defp chosen_service(nil, _), do: nil

  defp chosen_service(catalog, %{"service" => value}),
    do: Enum.find(catalog.services, &(&1.id == id(value)))

  defp suggested_end(catalog, draft, row) do
    with %{id: service, duration_minutes: duration} <- chosen_service(catalog, draft),
         {:ok, start} <- parse_time(row["start"]) do
      offer =
        Enum.find(
          catalog.offers,
          &(&1.service_id == service && &1.performer_id == id(row["trainer"]))
        )

      Elixir.Calendar.strftime(
        Time.add(start, (offer && offer.duration_minutes) || duration, :minute),
        "%H:%M"
      )
    else
      _ -> nil
    end
  end

  defp ordered_rows(rows, weekday) do
    rows
    |> Enum.filter(fn {_, row} -> row["weekday"] == weekday end)
    |> Enum.sort_by(fn {key, _} -> id(key) end)
  end

  defp append_rows(socket, rows) do
    a = socket.assigns

    if map_size(a.rows) + length(rows) <= @max_rows do
      {added, next} =
        Enum.map_reduce(rows, a.next_id, fn row, index -> {{to_string(index), row}, index + 1} end)

      assign(socket, rows: Map.merge(a.rows, Map.new(added)), next_id: next, error: nil)
    else
      assign(socket, error: gettext("Можно добавить до %{count} строк.", count: @max_rows))
    end
  end

  defp search_customers(socket) do
    a = socket.assigns
    query = String.trim(a.draft["customer_query"])

    if customer_access?(a.org) && String.length(query) in 2..100 do
      key = if Regex.match?(~r/^\+?[0-9 ()-]+$/, query), do: :phone, else: :name

      case Customers.search(a.actor, a.org.id, a.branch.id, {key, query}, 15) do
        {:ok, %{rows: rows}} -> assign(socket, matches: rows)
        _ -> assign(socket, matches: [])
      end
    else
      assign(socket, matches: [])
    end
  end

  defp occurrences(a, catalog, service) do
    with {:ok, first} <- Date.from_iso8601(a.draft["first"]),
         {:ok, last} <- Date.from_iso8601(a.draft["last"]),
         true <- Date.diff(last, first) in 0..365,
         {:ok, rules} <- validate_rows(a.rows, catalog, service, length(a.customers), a[:kind]),
         :ok <- check_weekdays(a.rows, first, last),
         dates = Enum.reject(Date.range(first, last), &(&1 in a.exclusions)),
         pairs =
           for(day <- dates, {_, rule} = entry <- rules, occurs?(day, rule, a), do: {day, entry}),
         true <- length(pairs) in 1..@max_occurrences,
         {:ok, {sessions, breaks}} <- expand(pairs, a),
         true <- sessions != [] do
      {:ok, sessions, breaks}
    else
      {:error, _} = error -> error
      _ -> {:error, :range}
    end
  end

  defp occurs?(day, %{weekday: weekday, original_dates: dates}, a) do
    if is_list(dates) && a.original_period == {a.draft["first"], a.draft["last"]},
      do: day in dates,
      else: Date.day_of_week(day) == weekday
  end

  defp check_weekdays(rows, first, last) do
    weekdays = MapSet.new(Date.range(first, last), &Date.day_of_week/1)

    missing =
      rows
      |> Map.values()
      |> Enum.map(& &1["weekday"])
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(weekdays, &1))
      |> Enum.sort()

    if missing == [], do: :ok, else: {:error, {:weekdays, missing}}
  end

  defp preview_count(rows, draft, exclusions, original_period) do
    with {:ok, first} <- Date.from_iso8601(draft["first"]),
         {:ok, last} <- Date.from_iso8601(draft["last"]),
         true <- Date.diff(last, first) in 0..365 do
      days = Enum.reject(Date.range(first, last), &(&1 in exclusions))
      context = %{draft: draft, original_period: original_period}

      rows
      |> Map.values()
      |> Enum.filter(&(&1["kind"] == "session"))
      |> Enum.sum_by(fn row ->
        rule = %{weekday: row["weekday"], original_dates: row["original_dates"]}
        Enum.count(days, &occurs?(&1, rule, context))
      end)
    end
  end

  defp validate_rows(rows, catalog, service, guests, kind) do
    group_trainers = MapSet.new(trainers(catalog, service), & &1.id)
    active = MapSet.new(catalog.people, & &1.id)

    rows
    |> Enum.sort_by(fn {key, _} -> id(key) end)
    |> Enum.reduce_while({:ok, []}, fn {_, row}, {:ok, acc} ->
      with {:ok, start} <- parse_time(row["start"]),
           {:ok, finish} <- parse_time(row["end"]),
           true <- Time.compare(start, finish) == :lt,
           true <- row["kind"] in ~w(session break) do
        base = %{
          weekday: row["weekday"],
          performer_id: id(row["trainer"]),
          start: start,
          end: finish,
          original_dates: row["original_dates"],
          public_booking_mode: row["public_booking_mode"]
        }

        if row["kind"] == "break" do
          if MapSet.member?(active, base.performer_id),
            do: {:cont, {:ok, [{:break, base} | acc]}},
            else: {:halt, {:error, :rows}}
        else
          case if(kind == :personal, do: 1, else: id(row["capacity"])) do
            capacity when capacity in 1..2_147_483_647 and capacity >= guests ->
              if MapSet.member?(group_trainers, base.performer_id) do
                room = String.trim(row["room"])
                rule = Map.merge(base, %{capacity: capacity, room: if(room != "", do: room)})
                {:cont, {:ok, [{:session, rule} | acc]}}
              else
                {:halt, {:error, :rows}}
              end

            _ ->
              {:halt, {:error, :capacity}}
          end
        end
      else
        _ -> {:halt, {:error, :rows}}
      end
    end)
  end

  defp expand(pairs, a) do
    now = DateTime.utc_now()

    Enum.reduce_while(pairs, {:ok, {[], []}}, fn {day, {type, rule}}, {:ok, {sessions, breaks}} ->
      with [start] <- Calendar.local_times(day, rule.start, a.branch),
           [finish] <- Calendar.local_times(day, rule.end, a.branch),
           true <- DateTime.after?(start, now) do
        case type do
          :break ->
            {:cont, {:ok, {sessions, [Map.put(rule, :day, day) | breaks]}}}

          :session ->
            spec = %{
              performer_id: rule.performer_id,
              capacity: rule.capacity,
              room: rule.room,
              public_booking_mode: rule.public_booking_mode || :online,
              starts_at: start,
              ends_at: finish,
              open_group_time: a.draft["allow_extension"] == "true"
            }

            {:cont, {:ok, {[spec | sessions], breaks}}}
        end
      else
        false -> {:halt, {:error, {:past, day}}}
        _ -> {:halt, {:error, {:ambiguous_or_missing_local_time, [day]}}}
      end
    end)
  end

  defp parse_time(<<_::binary-size(5)>> = time), do: Time.from_iso8601(time <> ":00")
  defp parse_time(_), do: {:error, :invalid_time}

  defp show_error(socket, {:error, {:unavailable, starts} = error}) do
    branch = socket.assigns.branch
    dates = starts |> Enum.map(&Calendar.local_date(&1, branch)) |> Enum.uniq() |> Enum.sort(Date)

    assign(socket, error: error_text(error, branch), conflict_dates: dates)
  end

  defp show_error(socket, {:error, {:break_unavailable, day}}),
    do:
      assign(socket,
        error:
          gettext("Перерыв на %{date} пересекается с записью или выходит за смену.", date: day),
        conflict_dates: [day]
      )

  defp show_error(socket, {:error, :customer_required}) do
    assign(socket,
      booking_search: true,
      customer_error: gettext("Выберите клиента."),
      error: nil,
      conflict_dates: []
    )
  end

  defp show_error(socket, reason) do
    personal? = socket.assigns[:kind] == :personal

    message =
      case reason do
        nil ->
          if personal?,
            do: gettext("Выберите персональную услугу."),
            else: gettext("Выберите групповую услугу.")

        {:error, :rows} ->
          gettext("Проверьте исполнителей и время начала и окончания в каждой строке.")

        {:error, :series_public_booking_protected} ->
          gettext(
            "В расписании есть занятия со скрытой записью или записью по телефону. Управляйте их доступностью в карточках занятий."
          )

        {:error, :series_protected} ->
          gettext(
            "В расписании есть прошедшие занятия, записи клиентов или история. Откройте расписание, чтобы управлять отдельными датами."
          )

        {:error, :capacity} ->
          if personal? do
            gettext("На каждое занятие можно записать одного клиента.")
          else
            gettext(
              "Укажите положительную вместимость. Мест должно хватать на всех выбранных клиентов."
            )
          end

        {:error, {:weekdays, missing}} ->
          days = Enum.map_join(missing, ", ", &Enum.at(@weekdays, &1 - 1))

          gettext(
            "В периоде нет выбранных дней: %{days}. Измените период или удалите строки этих дней.",
            days: days
          )

        {:error, :range} ->
          gettext(
            "Выберите период до года и не более %{count} занятий и перерывов. В периоде должно быть хотя бы одно занятие.",
            count: @max_occurrences
          )

        {:error, {:past, day}} ->
          gettext("Укажите будущее время. Прошедшая дата: %{date}.", date: day)

        {:error, {:participants, _}} ->
          if personal? do
            gettext(
              "Не удалось записать клиента на все даты. Проверьте расписание или выберите другого клиента."
            )
          else
            gettext(
              "Не удалось записать клиентов на все даты. Измените состав или создайте расписание без участников."
            )
          end

        {:error, failure} ->
          error_text(failure, socket.assigns.branch)

        _ ->
          gettext("Не удалось создать расписание.")
      end

    assign(socket, error: message, conflict_dates: [])
  end
end
