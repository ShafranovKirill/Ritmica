defmodule RitmicaWeb.GroupsLive.ScheduleEditor do
  import RitmicaWeb.GroupsLive.ScheduleEditor.Recurrence
  import RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleDraft
  import RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleSubmission
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1]
  import RitmicaWeb.GroupsLive.Workspace, only: [creation: 4, error_text: 2, trainers: 2]

  alias Ritmica.{Customers, Organizations, Permissions, Workplace}
  alias RitmicaWeb.{CustomerPicker, GroupNavigation}
  alias Ritmica.Organizations.BranchTime, as: Calendar

  @weekdays ~w(Пн Вт Ср Чт Пт Сб Вс)
  @max_rows 30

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
         spaces:
           RitmicaWeb.GroupsLive.Workspace.spaces(assigns.actor, assigns.org, assigns.branch),
         rows: rows,
         next_id: map_size(rows) + 1,
         original_period: {draft["first"], draft["last"]},
         source_revision: if(assigns[:source], do: assigns.source.revision),
         weekdays: Enum.with_index(@weekdays, 1),
         weekday: weekday,
         repeat?: draft["first"] != draft["last"],
         matches: nil,
         customers: customers,
         new_customer: nil,
         new_customers: [],
         customer_errors: %{},
         customer_search_error: nil,
         booking_search: false,
         error: nil,
         conflict_dates: [],
         space_overrides: %{},
         space_preview: [],
         space_reviewed?: false,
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

  defp defaults(
         %{source: %{series: series, dates: dates} = source, action: action} = assigns,
         _catalog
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
           "space_id" => to_string(session.space_id || ""),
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
           "space_id" => ""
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

    draft = %{
      draft
      | "service" => to_string(series.service_id),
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
        only_service(catalog)

    draft = %{
      initial_draft(date, date)
      | "service" => service && to_string(service.id)
    }

    row = %{
      "weekday" => weekday,
      "kind" => "session",
      "trainer" => assigns.params["staff_id"],
      "start" => Elixir.Calendar.strftime(NaiveDateTime.to_time(start), "%H:%M"),
      "end" => "",
      "capacity" => if(service, do: to_string(service.capacity), else: ""),
      "space_id" => ""
    }

    row = Map.put(row, "end", suggested_end(catalog, draft, row) || "")
    {draft, %{"1" => row}, weekday}
  end

  defp initial_draft(first, last) do
    %{
      "service" => nil,
      "first" => to_string(first),
      "last" => to_string(last),
      "comment" => "",
      "query" => "",
      "customer_query" => "",
      "public_booking_mode" => "hidden",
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
          selected? = customer_count(socket.assigns) > 0

          socket =
            assign(socket, customers: [], new_customer: nil, new_customers: [], matches: nil)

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
           matches: nil,
           customers: [],
           new_customer: nil,
           new_customers: [],
           error: gettext("Доступ к расписанию изменился. Откройте страницу заново.")
         )}
    end
  end

  defp current_org(a) do
    with {:ok, _} <- RitmicaWeb.WorkplaceAuth.current(a.work_token, "staff", a.actor),
         {:ok, orgs} <- Organizations.list_for_account(a.actor),
         %{} = org <- Enum.find(orgs, &(&1.id == a.org.id)),
         true <- editor_access?(org, a) do
      {:ok, org}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp editor_access?(org, a), do: GroupNavigation.can_schedule?(org, Map.get(a, :kind, :group))

  defp command("input", params, socket) do
    previous_query = socket.assigns.draft["customer_query"]
    socket = update_draft(socket, params, search?: true)

    socket =
      if params["_target"] == ["customer_query"] ||
           socket.assigns.draft["customer_query"] != previous_query,
         do: search_customers(socket),
         else: socket

    {:noreply, socket}
  end

  defp command("week", %{"day" => day}, socket) do
    if id(day) in 1..7, do: {:noreply, assign(socket, weekday: id(day))}, else: {:noreply, socket}
  end

  defp command("repeat", _, socket) do
    a = socket.assigns

    with {:ok, first} <- Date.from_iso8601(a.draft["first"]) do
      if a.repeat? do
        weekday = Date.day_of_week(first)

        {:noreply,
         assign(socket,
           repeat?: false,
           weekday: weekday,
           rows: remap_day(a.rows, a.weekday, weekday),
           draft: Map.put(a.draft, "last", a.draft["first"])
         )}
      else
        {:noreply,
         assign(socket,
           repeat?: true,
           draft: Map.put(a.draft, "last", later_draft_date(a.draft, first))
         )}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  defp command("add-row", _, socket),
    do: {:noreply, append_rows(socket, [new_row(socket.assigns, "session")])}

  defp command("add-break", _, socket) do
    if Permissions.available?(socket.assigns.org, :edit_schedule),
      do: {:noreply, append_rows(socket, [new_row(socket.assigns, "break")])},
      else: {:noreply, socket}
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

  defp command("customer-search", _, socket) do
    {:noreply, update(socket, :booking_search, &(!&1))}
  end

  defp command("customer-add", %{"id" => raw}, socket) do
    a = socket.assigns
    customer = Enum.find(a.matches || [], &(&1.id == id(raw)))

    if customer && can_select_customer?(a) &&
         !Enum.any?(a.customers, &(&1.id == customer.id)),
       do:
         {:noreply,
          assign(socket,
            customers: a.customers ++ [customer],
            draft: Map.put(a.draft, "customer_query", ""),
            matches: nil
          )},
       else: {:noreply, socket}
  end

  defp command("customer-create", _, %{assigns: %{matches: matches} = a} = socket)
       when is_list(matches) do
    query = a.draft["customer_query"]

    if can_select_customer?(a) && can_create_customer?(a.org) && CustomerPicker.searchable?(query) do
      {:noreply,
       assign(socket,
         new_customer: CustomerPicker.prefill(query),
         matches: nil,
         customer_errors: %{}
       )}
    else
      {:noreply, socket}
    end
  end

  defp command("customer-keep", _, %{assigns: %{new_customer: %{} = draft} = a} = socket) do
    with true <- can_create_customer?(a.org),
         {:ok, attrs, phone} <- new_customer_attrs(a),
         {:ok, _} <-
           Customers.check_new_phone(a.actor, a.org.id, a.branch.id, phone)
           |> CustomerPicker.result() do
      entry = %{
        ref: Workplace.random_token(),
        name: attrs["name"],
        values: draft,
        phone: phone
      }

      {:noreply,
       assign(socket,
         new_customer: nil,
         new_customers: a.new_customers ++ [entry],
         customer_errors: %{},
         draft: Map.put(a.draft, "customer_query", "")
       )}
    else
      {:error, {:customer_fields, errors}} -> {:noreply, assign(socket, customer_errors: errors)}
      _ -> {:noreply, socket}
    end
  end

  defp command("customer-discard", _, socket) do
    {:noreply,
     socket
     |> assign(new_customer: nil, customer_errors: %{}, matches: nil)
     |> update(:draft, &Map.put(&1, "customer_query", ""))}
  end

  defp command("customer-remove-new", %{"ref" => ref}, socket),
    do:
      {:noreply,
       update(socket, :new_customers, &Enum.reject(&1, fn entry -> entry.ref == ref end))}

  defp command("customer-remove", %{"id" => raw}, socket),
    do: {:noreply, update(socket, :customers, &Enum.reject(&1, fn c -> c.id == id(raw) end))}

  defp command(event, params, socket) when event in ~w(exclude restore preview-spaces) do
    case __MODULE__.ScheduleReview.review(event, params, socket) do
      {:error, reason} -> {:noreply, show_error(socket, reason)}
      reply -> reply
    end
  end

  defp command("save", params, socket) do
    socket = update_draft(socket, params)
    a = occurrence_draft(socket.assigns)

    with {:ok, catalog} <- creation(a.actor, a.org, a.branch, Map.get(a, :kind, :group)),
         %{id: service} = chosen <- chosen_service(catalog, a.draft),
         {:ok, sessions, breaks} <- occurrences(a, catalog, service),
         :ok <- validate_new_customer(a),
         attrs = %{
           name: chosen.name,
           kind: Map.get(a, :kind, :group),
           comment: String.trim(a.draft["comment"]),
           sessions: sessions,
           breaks: breaks,
           customers: Enum.map(a.customers, & &1.id)
         },
         {:ok, [series]} <- save_schedule_with_customers(a, service, attrs) do
      first = Enum.min_by(sessions, & &1.starts_at, DateTime)
      date = Calendar.local_date(first.starts_at, a.branch)

      message =
        if a[:action] == "edit", do: :group_schedule_updated, else: :group_schedule_created

      send(self(), {message, series, date, length(sessions)})

      {:noreply,
       socket
       |> assign(error: nil, conflict_dates: [])
       |> push_event("editor:saved", %{id: "group-series-form"})}
    else
      {:error, {:customer_fields, errors}} ->
        {:noreply, socket |> assign(customer_errors: errors) |> invalid()}

      reason ->
        {:noreply, socket |> show_error(reason) |> invalid()}
    end
  end

  defp command(_, _, socket), do: {:noreply, socket}

  defp invalid(socket), do: push_event(socket, "editor:invalid", %{id: "group-series-form"})

  defp new_row(a, kind) do
    %{
      "weekday" => a.weekday,
      "kind" => kind,
      "trainer" => nil,
      "start" => "",
      "end" => "",
      "capacity" =>
        if(kind == "session" && a.draft["service"], do: capacity(a.catalog, a.draft["service"])),
      "space_id" => ""
    }
  end

  defp later_draft_date(draft, first) do
    case Date.from_iso8601(draft["last"]) do
      {:ok, last} ->
        if Date.after?(last, first), do: to_string(last), else: to_string(Date.add(first, 21))

      _ ->
        to_string(Date.add(first, 21))
    end
  end

  defp validate_new_customer(%{new_customer: nil}), do: :ok

  defp validate_new_customer(a) do
    with {:ok, _, _} <- new_customer_attrs(a), do: :ok
  end

  defp new_customer_attrs(a) do
    with {:ok, attrs, phone} <- CustomerPicker.customer_with_phone(a.new_customer) do
      if Enum.any?(a.new_customers, &(&1.phone == phone)),
        do: CustomerPicker.result({:error, :customer_exists}),
        else: {:ok, attrs, phone}
    else
      {:error, errors} when is_map(errors) ->
        {:error, {:customer_fields, errors}}

      {:error, _} ->
        {:error, {:customer_fields, %{phone: gettext("Введите корректный номер телефона.")}}}
    end
  end

  defp only_service(%{services: [service]}), do: service
  defp only_service(_), do: nil

  defp service_options(catalog) do
    Enum.map(catalog.services, fn service ->
      Map.put(service, :duration, gettext("%{minutes} мин", minutes: service.duration_minutes))
    end)
  end

  defp row_trainers(catalog, %{"service" => service}, %{"kind" => "session"})
       when service not in [nil, ""],
       do: trainers(catalog, id(service))

  defp row_trainers(catalog, _, _), do: catalog.people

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
    query = a.draft["customer_query"]

    if customer_access?(a.org) && can_select_customer?(a) && CustomerPicker.searchable?(query) do
      case CustomerPicker.search(a.actor, a.org.id, a.branch.id, query) do
        {:ok, matches} ->
          assign(socket, matches: matches, customer_search_error: nil)

        {:error, _} ->
          assign(socket,
            matches: nil,
            customer_search_error: gettext("Поиск по этим данным недоступен.")
          )
      end
    else
      assign(socket, matches: nil, customer_search_error: nil)
    end
  end

  defp can_select_customer?(a) do
    a.new_customer == nil && customer_count(a) < if(a.kind == :personal, do: 1, else: 30)
  end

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

        {:error, :invalid_booking_mode} ->
          gettext("Выберите доступность персональных занятий.")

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
            count: __MODULE__.Recurrence.limit()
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
