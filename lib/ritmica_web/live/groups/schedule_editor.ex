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

  attr(:kind, :atom, required: true)
  attr(:spaces, :list, required: true)
  attr(:service_id, :integer, default: nil)
  attr(:row_key, :string, default: nil)
  attr(:session_id, :string, default: nil)
  attr(:space_id, :any, default: nil)
  attr(:capacity, :any, default: nil)
  attr(:minimum, :integer, default: 1)
  attr(:start, :string, required: true)
  attr(:finish, :string, required: true)

  def interval_fields(assigns) do
    assigns =
      assign(
        assigns,
        :multiple_spaces,
        length(Ritmica.Spaces.Selection.compatible(assigns.spaces, assigns.service_id)) > 1
      )

    ~H"""
    <% field_id = fn key -> if @row_key, do: "group-#{key}-#{@row_key}", else: "#{@session_id}-#{key}" end %>
    <% name = fn key -> if @row_key, do: "rows[#{@row_key}][#{key}]", else: key end %>
    <div :if={@kind == :group || @spaces != []} class={["schedule-editor-place", @kind == :group && @multiple_spaces && "schedule-editor-place-group"]}>
      <RitmicaWeb.SpaceField.field :if={!@row_key || @space_id != ""} id={field_id.("space")} name={name.("space_id")}
        value={@space_id} spaces={@spaces} service_id={@service_id} />
      <.field :if={@kind == :group} id={field_id.("capacity")} name={name.("capacity")}
        label={gettext("Вместимость")} unit={gettext("мест")} type="number" value={@capacity} min={@minimum} required={is_nil(@row_key)} />
    </div>
    <div class="group-schedule-times">
      <.field id={field_id.("start")} type="time" name={if @row_key, do: name.("start"), else: "time"}
        label={gettext("Начало")} value={@start} required={is_nil(@row_key)} />
      <.field id={field_id.("end")} type="time" name={if @row_key, do: name.("end"), else: "end_time"}
        label={gettext("Конец")} value={@finish} required={is_nil(@row_key)} />
    </div>
    """
  end

  @impl true
  def update(assigns, socket) do
    if Map.has_key?(socket.assigns, :draft) do
      # Keep the source selection paired with the revision shown in this form.
      {:ok, assign(socket, Map.delete(assigns, :source))}
    else
      socket = assign(socket, assigns)
      catalog = load_catalog(assigns)
      {draft, row, dates} = defaults(assigns, catalog)
      spaces = RitmicaWeb.GroupsLive.Workspace.spaces(assigns.actor, assigns.org, assigns.branch)
      row = select_space(row, spaces, draft["service"])
      selected_days = dates |> Enum.map(&Date.day_of_week/1) |> Enum.uniq()
      customers = copy_customers(assigns)

      {:ok,
       assign(socket,
         partial_edit?: assigns[:action] == "edit" && is_integer(assigns[:source][:kept_count]),
         draft: draft,
         catalog: catalog,
         spaces: spaces,
         row: row,
         original_dates: MapSet.new(dates),
         kept_days:
           MapSet.new(
             assigns[:source][:kept_times] || [],
             &Calendar.local_date(&1, assigns.branch)
           ),
         original_weekdays: selected_days,
         original_period: {draft["first"], draft["last"]},
         source_revision: if(assigns[:source], do: assigns.source.revision),
         weekdays: Enum.with_index(@weekdays, 1),
         selected_days: selected_days,
         matches: nil,
         customers: customers,
         new_customer: nil,
         new_customers: [],
         customer_errors: %{},
         customer_search_error: nil,
         error: nil,
         conflict_dates: [],
         review: nil,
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
         %{action: "edit", source: %{template: %{session: session} = template} = source} = assigns,
         catalog
       ) do
    # Suggest the next weekly occurrence in local time without copying participants.
    day = Calendar.local_date(session.starts_at, assigns.branch)
    last = source.kept_times |> List.last() |> Calendar.local_date(assigns.branch)
    from = Enum.max([last, assigns.day], Date)
    next = Date.add(day, 7 * (div(Date.diff(from, day), 7) + 1))

    {draft, row, _} =
      defaults(%{assigns | source: %{source | dates: [template], template: nil}}, catalog)

    {%{draft | "first" => to_string(next), "last" => to_string(next)}, row, [next]}
  end

  defp defaults(%{source: %{series: series, dates: dates}, action: action} = assigns, catalog)
       when action in ["copy", "edit"] do
    active = if action == "copy", do: Enum.reject(dates, & &1.session.cancelled_at), else: dates

    case active do
      [] ->
        defaults(%{assigns | action: "new"}, catalog)

      [_ | _] ->
        template = Enum.find(active, hd(active), &(&1.session.id in assigns.source.regular_ids))
        session = template.session
        branch = assigns.branch
        days = Enum.map(active, &Calendar.local_date(&1.session.starts_at, branch)) |> Enum.uniq()
        first = hd(days)

        offset =
          if action == "copy" && Date.before?(first, assigns.day),
            do: 7 * ceil(Date.diff(assigns.day, first) / 7),
            else: 0

        days = Enum.map(days, &Date.add(&1, offset))

        draft = %{
          initial_draft(hd(days), List.last(days))
          | "service" => to_string(series.service_id),
            "comment" => series.comment || ""
        }

        local = fn time ->
          Elixir.Calendar.strftime(DateTime.shift_zone!(time, branch.time_zone), "%H:%M")
        end

        row = %{
          "trainer" => to_string(session.performer_id),
          "start" => local.(session.starts_at),
          "end" => local.(session.ends_at),
          "capacity" => to_string(session.capacity),
          "space_id" => to_string(session.space_id),
          "public_booking_mode" => session.public_booking_mode
        }

        {draft, row, days}
    end
  end

  defp defaults(assigns, catalog) do
    start = start_value(assigns)
    date = NaiveDateTime.to_date(start)

    service =
      chosen_service(catalog, %{"service" => assigns.params["group_service"]}) ||
        only_service(catalog)

    last = if assigns.params["starts"], do: date, else: Date.add(date, 21)

    draft = %{
      initial_draft(date, last)
      | "service" => service && to_string(service.id)
    }

    row = %{
      "trainer" => assigns.params["staff_id"],
      "start" => Elixir.Calendar.strftime(NaiveDateTime.to_time(start), "%H:%M"),
      "end" => "",
      "capacity" => if(service, do: to_string(service.capacity), else: ""),
      "space_id" => assigns.params["space_id"]
    }

    row = Map.put(row, "end", suggested_end(catalog, draft, row) || "")
    {draft, row, [date]}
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

        socket =
          if event == "exclude", do: socket, else: assign(socket, review: nil, conflict_dates: [])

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

  defp command(event, params, socket) when event in ~w(exclude restore check-schedule) do
    case __MODULE__.ScheduleReview.review(event, params, socket) do
      {:error, reason} -> {:noreply, socket |> show_error(reason) |> invalid()}
      reply -> reply
    end
  end

  defp command("save", params, socket) do
    socket = update_draft(socket, params)
    a = socket.assigns

    with {:ok, catalog} <- creation(a.actor, a.org, a.branch, Map.get(a, :kind, :group)),
         %{id: service} = chosen <- chosen_service(catalog, a.draft),
         {:ok, sessions} <- occurrences(a, catalog, service),
         :ok <- validate_new_customer(a),
         attrs = %{
           name: chosen.name,
           kind: Map.get(a, :kind, :group),
           comment: String.trim(a.draft["comment"]),
           sessions: sessions,
           breaks: [],
           customers: Enum.map(a.customers, & &1.id)
         },
         attrs =
           if(a.partial_edit?,
             do: Map.put(attrs, :editable_ids, a.source.editable_ids),
             else: attrs
           ),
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

  defp row_trainers(catalog, %{"service" => service}) when service not in [nil, ""],
    do: trainers(catalog, id(service))

  defp row_trainers(catalog, _), do: catalog.people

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

        {:error, :no_days} ->
          gettext("Выберите хотя бы один день недели.")

        {:error, :rows} ->
          gettext("Проверьте исполнителя и время начала и окончания.")

        {:error, :invalid_booking_mode} ->
          gettext("Выберите доступность персональных занятий.")

        {:error, :series_public_booking_protected} ->
          gettext(
            "В расписании есть занятия со скрытой записью или записью по телефону. Управляйте их доступностью в карточках занятий."
          )

        {:error, :booked_series_reduction} ->
          gettext(
            "В серии есть записи клиентов. Сохраните все даты или отмените нужное занятие в его карточке."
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
            "В периоде нет выбранных дней: %{days}. Измените период или снимите галочки.",
            days: days
          )

        {:error, :range} ->
          gettext(
            "Выберите период до года и не более %{count} занятий. В периоде должно быть хотя бы одно занятие.",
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
