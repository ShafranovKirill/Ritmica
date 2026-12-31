defmodule RitmicaWeb.WindowEditor do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.Organizations.BranchTime, as: Calendar
  alias Ritmica.WindowAccess
  alias Ritmica.Organizations.LocationDetails
  alias RitmicaWeb.AdminFields

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if socket.assigns[:draft] do
      {:ok, socket}
    else
      selected = List.first(assigns.selection) || %{}
      {opens, closes} = LocationDetails.default_window(assigns.branch, assigns.day)

      start =
        selected[:starts] || assigns.params["starts"] || "#{assigns.day}T#{opens}:00"

      person =
        Enum.find(
          assigns.people,
          &(to_string(&1.id) == to_string(selected[:person] || assigns.params["staff_id"]))
        ) || List.first(assigns.people)

      draft = %{
        "person" => person && to_string(person.id),
        "date" => String.slice(start, 0, 10),
        "start" => String.slice(start, 11, 5),
        "end" =>
          String.slice(
            selected[:finish] || assigns.params["finish"] ||
              if(assigns.params["starts"], do: end_clock(start), else: closes <> ":00"),
            -8..-4//1
          ),
        "space_id" => "",
        "kind" =>
          cond do
            selected[:kind] ->
              to_string(selected.kind)

            assigns.params["kind"] == "closed" && WindowAccess.can_edit?(assigns.org) ->
              "closed"

            assigns.params["kind"] == "group" or not WindowAccess.can_open?(assigns.org) ->
              "group"

            true ->
              "open"
          end,
        "services" =>
          Enum.map(
            selected[:services] || List.wrap(assigns.params["group_service"]),
            &to_string/1
          )
      }

      categories =
        case Ritmica.Catalog.branch_categories(assigns.actor, assigns.org.id, assigns.branch.id) do
          {:ok, categories} -> categories
          _ -> []
        end

      spaces =
        case Ritmica.Spaces.list_spaces(assigns.actor, assigns.org.id, assigns.branch.id) do
          {:ok, spaces} -> spaces
          _ -> []
        end

      {:ok,
       socket
       |> assign(
         spaces: spaces,
         group_items: [],
         categories: categories,
         date_month: nil,
         query: "",
         reviewed: false,
         plan: nil,
         error: nil,
         ambiguous: false,
         key: Ecto.UUID.generate()
       )
       |> put_draft(draft)}
    end
  end

  defp end_clock(start) do
    case NaiveDateTime.from_iso8601(start) do
      {:ok, dt} ->
        NaiveDateTime.add(dt, 60, :minute) |> NaiveDateTime.to_time() |> Time.to_string()

      _ ->
        "11:00:00"
    end
  end

  defp put_draft(socket, draft) do
    a = socket.assigns
    person = Enum.find(a.people, &(to_string(&1.id) == draft["person"]))

    people =
      if a.selecting and a.selection != [],
        do: Enum.uniq_by(a.selection, & &1.person) |> Enum.map(& &1.person),
        else: List.wrap(person && person.id)

    offers =
      Enum.reduce(people, nil, fn id, common ->
        rows =
          case Ritmica.Scheduling.window_offers(a.actor, a.org.id, a.branch.id, id) do
            {:ok, rows} -> rows
            _ -> []
          end

        if common,
          do: Enum.filter(common, fn o -> Enum.any?(rows, &(&1.service_id == o.service_id)) end),
          else: rows
      end) || []

    assign(socket, draft: draft, offers: offers, plan: nil, error: nil)
  end

  defp choose_type?(a) do
    WindowAccess.can_open?(a.org) && a.params["kind"] != "closed" &&
      RitmicaWeb.GroupNavigation.enabled?(a.org) &&
      WindowAccess.can_place_groups?(a.org) && is_nil(a.params["group_series"]) &&
      !Enum.any?(a.selection, & &1[:source_id])
  end

  defp form_draft(socket, fields) do
    previous = socket.assigns.draft

    draft =
      Map.merge(
        previous,
        Map.take(fields, ~w(person start end capacity fold repeats count space_id))
      )

    services =
      case fields["service"] do
        nil ->
          previous["services"]

        "all" ->
          []

        "existing" ->
          (List.first(socket.assigns.selection) || %{})
          |> Map.get(:services, [])
          |> Enum.map(&to_string/1)

        id ->
          [id]
      end

    kind =
      if fields["window_type"] in ["group", "open"] && choose_type?(socket.assigns),
        do: fields["window_type"],
        else: previous["kind"]

    services =
      if draft["person"] != previous["person"] or kind != previous["kind"], do: [], else: services

    draft = Map.put(draft, "kind", kind)
    Map.merge(draft, %{"services" => services, "repeats" => fields["repeats"]})
  end

  @impl true
  def handle_event("open-date", _, socket) do
    date = Date.from_iso8601!(socket.assigns.draft["date"])
    {:noreply, assign(socket, date_month: Date.beginning_of_month(date))}
  end

  def handle_event("close-date", _, socket), do: {:noreply, assign(socket, date_month: nil)}

  def handle_event("month", %{"by" => by}, %{assigns: %{date_month: %Date{} = month}} = socket)
      when by in ~w(-12 -1 1 12) do
    {:noreply, assign(socket, date_month: Date.shift(month, month: String.to_integer(by)))}
  end

  def handle_event("day", %{"date" => value}, socket) do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        draft = Map.put(socket.assigns.draft, "date", value)

        draft =
          if socket.assigns.selection == [] &&
               date != Date.from_iso8601!(socket.assigns.draft["date"]) do
            {from, to} = LocationDetails.default_window(socket.assigns.branch, date)
            Map.merge(draft, %{"start" => from, "end" => to})
          else
            draft
          end

        {:noreply,
         assign(socket,
           date_month: nil,
           draft: draft,
           plan: nil,
           error: nil
         )}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("change", %{"_target" => ["w", "service_query"], "w" => fields}, socket),
    do: {:noreply, assign(socket, query: fields["service_query"])}

  def handle_event("change", %{"w" => fields}, socket) do
    draft = form_draft(socket, fields)
    reset = Enum.any?(~w(person kind), &(draft[&1] != socket.assigns.draft[&1]))
    query = if reset, do: "", else: fields["service_query"] || ""
    {:noreply, socket |> assign(query: query) |> put_draft(draft)}
  end

  def handle_event("preview", %{"w" => fields}, socket) do
    socket = put_draft(socket, form_draft(socket, fields))
    a = socket.assigns

    with {:ok, items} <- instances(a),
         {:ok, checked} <-
           Ritmica.Scheduling.preview_windows(a.actor, a.org.id, a.branch.id, items) do
      {:noreply, assign(socket, plan: checked, group_items: items)}
    else
      {:error, {:ambiguous, _, _, _} = reason} ->
        {:noreply, assign(socket, error: message(reason), ambiguous: true)}

      {:error, reason} ->
        {:noreply, assign(socket, error: message(reason))}

      _ ->
        {:noreply, assign(socket, error: message(:invalid_selection))}
    end
  end

  def handle_event("change-spaces", %{"date_space" => changes}, socket) do
    a = socket.assigns

    items =
      a.group_items
      |> Enum.map(fn item ->
        case Map.fetch(changes, item_key(item)) do
          {:ok, ""} -> item
          {:ok, value} -> %{item | space_id: AdminFields.id(value)}
          :error -> item
        end
      end)

    case Ritmica.Scheduling.preview_windows(a.actor, a.org.id, a.branch.id, items) do
      {:ok, checked} -> {:noreply, assign(socket, plan: checked, error: nil)}
      {:error, reason} -> {:noreply, assign(socket, error: message(reason))}
    end
  end

  def handle_event("back-to-form", _, socket),
    do: {:noreply, assign(socket, plan: nil, error: nil, reviewed: true)}

  def handle_event(
        "remove",
        _,
        %{
          assigns:
            %{
              selection: [%{source_id: id, source_revision: revision}],
              selecting: false,
              split_series: false
            } = a
        } = socket
      ) do
    actor = a.actor

    with {:ok, _} <- RitmicaWeb.WorkplaceAuth.current(a.work_token, "staff", actor),
         {:ok, _} <- Ritmica.Scheduling.remove_window(actor, a.org.id, a.branch.id, id, revision) do
      send(self(), :window_removed)
      {:noreply, socket}
    else
      _ ->
        {:noreply,
         assign(socket,
           error:
             gettext("Не удалось отменить окно. Проверьте, что оно ещё свободно и не изменилось.")
         )}
    end
  end

  def handle_event("remove", _, socket), do: {:noreply, socket}

  def handle_event("apply", _, socket) do
    a = socket.assigns

    checked =
      if a.draft["kind"] == "group",
        do: a.plan || [],
        else: Enum.filter(a.plan || [], &is_nil(&1.conflict))

    if checked == [] or Enum.any?(checked, & &1.conflict) do
      {:noreply, socket}
    else
      apply_plan(socket, checked)
    end
  end

  defp apply_plan(socket, checked) do
    a = socket.assigns
    actor = a.actor

    result =
      with {:ok, _} <- RitmicaWeb.WorkplaceAuth.current(a.work_token, "staff", actor),
           do:
             Ritmica.Scheduling.apply_windows(
               a.actor,
               a.org.id,
               a.branch.id,
               Enum.map(checked, & &1.item),
               checked,
               a.key
             )

    case result do
      {:ok, _} ->
        changed = Enum.reject(checked, &(&1.unchanged || &1.existing))
        first = hd(if changed == [], do: checked, else: changed).item
        local = DateTime.shift_zone!(first.starts_at, a.branch.time_zone)

        send(
          self(),
          {:windows_applied, Date.to_iso8601(DateTime.to_date(local)),
           Elixir.Calendar.strftime(local, "%H:%M"), first.performer_id, length(changed)}
        )

        {:noreply, socket}

      {:error, {:review, fresh}} ->
        updated = Map.new(fresh, &{&1.item, &1})
        fresh = Enum.map(a.plan, &Map.get(updated, &1.item, &1))

        {:noreply,
         assign(socket,
           plan: fresh,
           error: gettext("Расписание изменилось. Проверьте даты ещё раз.")
         )}

      _ ->
        {:noreply, assign(socket, error: message(:invalid_selection))}
    end
  end

  defp instances(%{selection: [_ | _] = selection} = a) do
    first = hd(selection)

    offers =
      selection
      |> Enum.map(& &1.person)
      |> Enum.uniq()
      |> Map.new(fn person ->
        {person, Ritmica.Scheduling.window_offers(a.actor, a.org.id, a.branch.id, person)}
      end)

    draft = a.draft

    with {:ok, day} <- Date.from_iso8601(draft["date"] || ""),
         {:ok, time} <- clock(draft["start"]),
         {:ok, ending} <- clock(draft["end"] || String.slice(first.finish, 11, 5)) do
      base = NaiveDateTime.from_iso8601!(first.starts)
      delta = NaiveDateTime.diff(NaiveDateTime.new!(day, time), base)

      finish_delta =
        Time.diff(ending, NaiveDateTime.from_iso8601!(first.finish) |> NaiveDateTime.to_time())

      Enum.reduce_while(selection, {:ok, []}, fn entry, {:ok, rows} ->
        moved = NaiveDateTime.add(NaiveDateTime.from_iso8601!(entry.starts), delta)
        starts = moved |> NaiveDateTime.to_time() |> Time.to_string() |> String.slice(0, 5)

        ending =
          entry.finish
          |> NaiveDateTime.from_iso8601!()
          |> NaiveDateTime.add(finish_delta)
          |> NaiveDateTime.to_time()
          |> Time.to_string()
          |> String.slice(0, 5)

        date = Date.to_iso8601(NaiveDateTime.to_date(moved))

        one =
          Map.merge(draft, %{
            "person" => to_string(entry.person),
            "date" => date,
            "start" => starts,
            "end" => ending,
            "repeats" => nil
          })

        with {:ok, offers} <- Map.fetch!(offers, entry.person),
             {:ok, [row]} <-
               instances(
                 Map.merge(a, %{
                   draft: one,
                   selection: [],
                   offers: offers,
                   editing_existing: !!entry[:source_id]
                 })
               ) do
          if MapSet.new(one["services"] || []) !=
               MapSet.new(Enum.map(row.service_ids || [], &to_string/1)) and row.kind != :closed do
            {:halt, {:error, :offer}}
          else
            {:cont,
             {:ok,
              rows ++
                [
                  Map.merge(row, %{
                    source_id: entry[:source_id],
                    source_revision: entry[:source_revision],
                    split_series: a.split_series
                  })
                ]}}
          end
        else
          error -> {:halt, error}
        end
      end)
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp instances(%{draft: d} = a) do
    with {person, ""} <- Integer.parse(d["person"] || ""),
         {:ok, first} <- Date.from_iso8601(d["date"] || ""),
         {:ok, start} <- clock(d["start"]),
         {:ok, days} <- dates(first, d),
         kind when not is_nil(kind) <-
           %{"open" => :open, "closed" => :closed, "exact" => :exact, "group" => :group}[
             d["kind"]
           ] do
      services =
        for offer <- a.offers,
            to_string(offer.service_id) in List.wrap(d["services"]),
            do: offer.service_id

      space_id =
        if kind == :group,
          do: RitmicaWeb.SpaceField.selected_id(a.spaces, List.first(services), d["space_id"])

      if (kind != :group or d["capacity"] in [nil, ""] or is_integer(capacity(d["capacity"]))) and
           (kind == :closed or
              MapSet.new(d["services"] || []) == MapSet.new(services, &to_string/1)) do
        Enum.reduce_while(days, {:ok, []}, fn day, {:ok, acc} ->
          with {:ok, instant} <- resolve(day, start, a.branch, d["fold"]),
               {:ok, left, right} <- bounds(kind, instant, day, start, start, services, a),
               :ok <- within_branch_hours(a, day, left, right) do
            item = %{
              performer_id: person,
              kind: kind,
              starts_at: left,
              ends_at: right,
              service_ids: if(services != [] and kind != :closed, do: services),
              capacity: capacity(d["capacity"]),
              space_id: space_id,
              session_start: if(kind in [:exact, :group], do: instant),
              group_series: RitmicaWeb.AdminFields.id(a.params["group_series"]),
              replace: d["replace"] == "true",
              override_day_off: d["override"] == "true"
            }

            {:cont, {:ok, [item | acc]}}
          else
            error -> {:halt, error}
          end
        end)
        |> case do
          {:ok, rows} -> {:ok, Enum.reverse(rows)}
          error -> error
        end
      else
        {:error, :limit}
      end
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp capacity(value) do
    case Integer.parse(value || "") do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp clock(<<hour, ?:, minutes::binary-size(2)>>), do: clock("0" <> <<hour, ?:>> <> minutes)
  defp clock(value), do: Time.from_iso8601((value || "") <> ":00")

  defp within_branch_hours(%{editing_existing: true}, _, _, _), do: :ok

  defp within_branch_hours(a, day, left, right) do
    local = fn time -> time |> DateTime.shift_zone!(a.branch.time_zone) |> DateTime.to_naive() end

    with {opens, closes} <- LocationDetails.window_bounds(a.branch, day),
         true <- NaiveDateTime.compare(local.(left), opens) != :lt,
         true <- NaiveDateTime.compare(local.(right), closes) != :gt do
      :ok
    else
      _ -> {:error, :branch_closed}
    end
  end

  defp dates(first, %{"repeats" => "true"} = draft) do
    case capacity(draft["count"] || "2") do
      n when n in 2..104 -> {:ok, Enum.map(0..(n - 1), &Date.add(first, &1 * 7))}
      _ -> {:error, :limit}
    end
  end

  defp dates(first, _draft), do: {:ok, [first]}

  defp resolve(day, time, branch, fold) do
    case Calendar.local_times(day, time, branch) do
      [instant] ->
        {:ok, instant}

      [first, second] when fold in ["first", "second"] ->
        {:ok, if(fold == "first", do: first, else: second)}

      [first, second] ->
        {:error, {:ambiguous, day, first, second}}

      [] ->
        {:error, {:gap, day}}
    end
  end

  defp bounds(kind, instant, _, _, _, [id], a) when kind in [:exact, :group] do
    offer = Enum.find(a.offers, &(&1.service_id == id))

    {left, right} =
      Calendar.occupied_span(
        instant,
        DateTime.add(instant, offer.duration_minutes, :minute),
        offer
      )

    {:ok, left, right}
  end

  defp bounds(kind, _, _, _, _, _, _) when kind in [:exact, :group], do: {:error, :offer}

  defp bounds(_, instant, day, time, start, _, a) do
    with {:ok, finish} <- clock(a.draft["end"]),
         delta = Time.diff(finish, start),
         true <- delta != 0,
         wall =
           NaiveDateTime.new!(day, time)
           |> NaiveDateTime.add(if(delta < 0, do: delta + 86400, else: delta)),
         {:ok, right} <-
           resolve(
             NaiveDateTime.to_date(wall),
             NaiveDateTime.to_time(wall),
             a.branch,
             a.draft["fold"]
           ) do
      {:ok, instant, right}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_selection}
    end
  end

  defp message({:space, reason}), do: reason
  defp message(:occupied), do: gettext("Время занято")
  defp message(:series_start), do: gettext("На это время уже запланирована дата серии")
  defp message(:overlap), do: gettext("Пересечение с другим окном")
  defp message(:day_off), do: gettext("На эту дату установлен выходной")

  defp message(:outside_shift),
    do: gettext("Размещение вне смены требует права изменения графика")

  defp message(:break), do: gettext("Интервал пересекает перерыв")

  defp message(:branch_closed), do: gettext("Выберите интервал в часы работы локации.")

  defp message(:offer),
    do: gettext("Проверьте назначение услуги. Для точного старта выберите одну услугу.")

  defp message(:limit), do: gettext("Проверьте время и число экземпляров. Допустимо от 1 до 104.")

  defp message({:gap, day}),
    do:
      gettext("В эту дату местное время отсутствует") <> " · #{RitmicaWeb.Values.date_label(day)}"

  defp message({:ambiguous, day, a, b}),
    do:
      gettext("Выберите первое или второе вхождение времени") <>
        " · #{RitmicaWeb.Values.date_label(day)} · UTC #{Elixir.Calendar.strftime(a, "%H:%M")} / #{Elixir.Calendar.strftime(b, "%H:%M")}"

  defp message(_), do: gettext("Проверьте сотрудника, даты и границы окна.")

  defp item_key(item), do: "#{item.performer_id}-#{DateTime.to_unix(item.starts_at)}"

  defp review_status(row) do
    cond do
      row.conflict -> {"conflict", message(row.conflict)}
      row.cabinet_only -> {"neutral", gettext("Доступно только в кабинете")}
      row.replace != [] -> {"warning", gettext("Заменить пересекающуюся часть ручного правила")}
      row.unchanged || row.existing -> {"neutral", gettext("Уже открыто")}
      true -> {"available", gettext("Можно применить")}
    end
  end

  @impl true
  def render(assigns) do
    selected = assigns.selection
    batch = assigns.selecting && selected != []
    editing = Enum.any?(selected, & &1[:source_id])
    group = assigns.draft["kind"] == "group"
    offers = Enum.filter(assigns.offers, &(&1.service_type == "group" == group))
    existing = (List.first(selected) || %{}) |> Map.get(:services, []) |> Enum.map(&to_string/1)

    available = Map.new(offers, &{to_string(&1.service_id), &1.service_name})

    original =
      case existing do
        [] ->
          []

        [id] ->
          if Map.has_key?(available, id), do: [], else: [{gettext("Недоступная услуга"), id}]

        ids ->
          [
            {Enum.map_join(ids, ", ", &Map.get(available, &1, gettext("Недоступная услуга"))),
             "existing"}
          ]
      end

    shortcuts = Enum.map(original, fn {name, id} -> %{id: id, name: name} end)

    shortcuts =
      if assigns.draft["kind"] == "open" do
        [
          %{name: gettext("Любая услуга"), id: "all"}
          | shortcuts
        ]
      else
        shortcuts
      end

    categories = MapSet.new(assigns.categories, & &1.id)

    items =
      Enum.sort_by(offers, & &1.service_name)
      |> Enum.map(fn offer ->
        %{
          name: offer.service_name,
          id: offer.service_id,
          category_id: if(MapSet.member?(categories, offer.category_id), do: offer.category_id),
          duration: gettext("%{minutes} мин", minutes: offer.duration_minutes)
        }
      end)

    service =
      case assigns.draft["services"] do
        [] when group -> List.first(items, %{id: nil}).id
        [] -> "all"
        [id] -> id
        _ -> "existing"
      end

    assigns =
      assign(assigns,
        hours:
          LocationDetails.hours_on(assigns.branch, Date.from_iso8601!(assigns.draft["date"])),
        available_count: Enum.count(assigns.plan || [], &is_nil(&1.conflict)),
        choose_type: choose_type?(assigns),
        batch: batch,
        editing: editing,
        single_window:
          !batch && !assigns.split_series && length(selected) == 1 &&
            List.first(selected)[:source_id],
        group: group,
        shortcuts: shortcuts,
        items: items,
        service: service
      )

    ~H"""
    <div>
    <AdminFields.create_dialog id="window-editor" trigger={cond do
      @batch -> "window-batch-trigger"
      @single_window -> "journal-manual-#{@single_window}-trigger"
      @params["kind"] == "closed" && @params["staff_id"] -> "journal-staff-#{@params["staff_id"]}-#{@day}"
      true -> "window-open"
    end} title={cond do
      @plan -> gettext("Предпросмотр")
      @single_window -> gettext("Изменить окно")
      @editing -> gettext("Изменить окна")
      @batch -> gettext("Добавить несколько окон")
      @draft["kind"] == "closed" -> gettext("Техническое закрытие")
      @draft["kind"] == "group" -> gettext("Групповое занятие")
      true -> gettext("Добавить окно")
    end} close_path={@close_path}>
      <form :if={is_nil(@plan)} id="window-editor-form" data-admin-editor data-editor-key={@key} data-editor-preview phx-mounted={@reviewed && Phoenix.LiveView.JS.focus(to: "#window-preview-trigger")} class="window-editor-form" phx-change="change" phx-submit="preview" phx-target={@myself}>
        <div class="window-editor-columns">
          <div class="window-editor-left">
          <SaladUI.Card.card class="window-editor-section">
            <AdminFields.field :if={@selection == []} id="window-person" name="w[person]" type="select" label={gettext("Сотрудник")} value={@draft["person"]} options={Enum.map(@people,&{&1.name,&1.id})} staff={@people}/>
            <input :if={@selection != []} type="hidden" name="w[person]" value={@draft["person"]}/>
            <div :if={@selection != []} class="work-field"><span>{gettext("Сотрудник")}</span><strong>{Enum.map(@selection, & &1.person) |> Enum.uniq() |> Enum.map_join(", ", &Map.get(@performer_names,&1))}</strong></div>
            <AdminFields.field :if={@choose_type} id="window-type" name="w[window_type]" type="select" label={gettext("Тип окна")} value={@draft["kind"]} options={[{gettext("Индивидуальная запись"),"open"},{gettext("Групповое занятие"),"group"}]}/>
            <div :if={!@choose_type && @group} class="work-field"><span>{gettext("Тип окна")}</span><strong>{gettext("Групповое занятие")}</strong></div>
          </SaladUI.Card.card>
          <SaladUI.Card.card class="window-editor-section">
            <h3>{if @batch, do: gettext("Выбранные интервалы"), else: gettext("Дата и время")}</h3>
            <ul :if={@batch} class="window-editor-intervals"><li :for={item <- @selection}>{RitmicaWeb.JournalComponents.window_selection_label(item)} · {@performer_names[item.person]}</li></ul>
            <input :if={!@batch} type="hidden" name="w[date]" value={@draft["date"]}/>
            <RitmicaWeb.WorkplaceControls.button :if={!@batch} id="window-date-trigger" type="button" variant="outline" aria-haspopup="dialog" phx-click="open-date" phx-target={@myself}>
              <RitmicaWeb.JournalComponents.journal_icon name="calendar-days"/> {RitmicaWeb.JournalComponents.window_date_label(Date.from_iso8601!(@draft["date"]))}
            </RitmicaWeb.WorkplaceControls.button>
            <p :if={!@batch} class="work-hint">{if @hours, do: gettext("Часы локации: %{from}–%{to}", from: @hours["from"], to: @hours["to"]), else: gettext("Локация закрыта в этот день")}</p>
            <div :if={!@batch && (@hours || @editing)} class="window-editor-times">
              <AdminFields.field name="w[start]" type="text" maxlength="5" pattern="([01]?[0-9]|2[0-3]):[0-5][0-9]" placeholder="09:30" label={gettext("Начало")} value={@draft["start"]} required/>
              <AdminFields.field :if={@draft["kind"] not in ["exact","group"]} name="w[end]" type="text" maxlength="5" pattern="([01]?[0-9]|2[0-3]):[0-5][0-9]" placeholder="09:30" label={gettext("Конец")} value={@draft["end"]} required/>
            </div>
            <SaladUI.Label.label :if={!@batch && !@editing} class="work-check"><RitmicaWeb.WorkplaceControls.checkbox name="w[repeats]" value="true" checked={@draft["repeats"] == "true"}/>{gettext("Повторять еженедельно")}</SaladUI.Label.label>
            <AdminFields.field :if={@draft["repeats"] == "true"} type="number" name="w[count]" unit={gettext("нед.")} min="2" max="104" label={gettext("Количество недель (включая первую)")} value={@draft["count"] || "2"} required/>
            <AdminFields.field :if={@ambiguous} id="window-fold" type="select" name="w[fold]" label={gettext("При переводе часов назад")} options={[{gettext("Уточнить при совпадении"),""},{gettext("Первое вхождение"),"first"},{gettext("Второе вхождение"),"second"}]} value={@draft["fold"]}/>
          </SaladUI.Card.card>
          </div>
          <SaladUI.Card.card :if={@draft["kind"] != "closed"} class="window-editor-section window-service-section">
            <h3>{gettext("Услуга")}</h3>
            <p :if={@draft["kind"] == "open" && @items == [] && @service == "all"} class="ritmica-empty-inline work-hint">{if @batch, do: gettext("Для выбранных интервалов нет общей услуги."), else: gettext("У сотрудника нет назначенных индивидуальных услуг в этой локации.")}</p>
            <RitmicaWeb.ServicePicker.picker id="window-service" name="w[service]" value={@service} query_name="w[service_query]" query={@query} categories={@categories} items={@items} shortcuts={@shortcuts}/>
            <AdminFields.field :if={@group} type="number" name="w[capacity]" min="1" label={gettext("Вместимость")} unit={gettext("мест")} value={@draft["capacity"]} placeholder={gettext("Из карточки занятия")}/>
            <RitmicaWeb.SpaceField.field :if={@group} id="window-space" name="w[space_id]"
              value={@draft["space_id"]} spaces={@spaces} service_id={@service} />
          </SaladUI.Card.card>
        </div>
        <RitmicaWeb.WorkplaceControls.alert :if={@error}>{@error}</RitmicaWeb.WorkplaceControls.alert>
        <footer class="window-editor-actions">
          <RitmicaWeb.WorkplaceControls.button :if={@single_window} type="button" variant="outline"
            phx-click="remove" phx-target={@myself} data-confirm={gettext("Отменить это окно?")}>{gettext("Отменить окно")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button id="window-preview-trigger" variant="primary">{gettext("Предпросмотр")}</RitmicaWeb.WorkplaceControls.button></footer>
      </form>
      <section :if={@plan} id="window-preview" data-dirty class="window-editor-review" tabindex="-1" aria-labelledby="window-editor-title" phx-mounted={Phoenix.LiveView.JS.focus()}>
        <div class="window-review-summary">
          <div>
            <span class="work-context-caption">{if @group, do: gettext("Групповое занятие"), else: gettext("Индивидуальная запись")}</span>
            <h3>{if @draft["kind"] == "closed", do: gettext("Закрыто"), else: Enum.find_value(@items ++ @shortcuts, fn option -> if to_string(option.id) == to_string(@service), do: option.name end)}</h3>
          </div>
          <span class="window-review-count">{gettext("Доступно окон: %{available} из %{total}", available: @available_count, total: length(@plan))}</span>
        </div>
        <RitmicaWeb.WorkplaceControls.alert :if={@error}>{@error}</RitmicaWeb.WorkplaceControls.alert>
        <SaladUI.Card.card class="window-review-card">
          <form id="window-date-spaces" phx-change="change-spaces" phx-target={@myself}>
          <ul aria-label={gettext("Интервалы")}>
            <li :for={r <- @plan}>
              <% from = DateTime.shift_zone!(r.item.starts_at, @branch.time_zone) %>
              <% finish = DateTime.shift_zone!(r.item.ends_at, @branch.time_zone) %>
              <div class="window-review-slot">
                <strong>{Elixir.Calendar.strftime(from, "%H:%M")}–{Elixir.Calendar.strftime(finish, "%H:%M")}</strong>
                <span>{RitmicaWeb.JournalComponents.window_date_label(from)}{if Date.compare(from, finish) != :eq, do: " — " <> RitmicaWeb.JournalComponents.window_date_label(finish)}</span>
                <small>{@performer_names[r.item.performer_id]}</small>
                <RitmicaWeb.SpaceField.field :if={@group} id={"window-date-space-#{item_key(r.item)}"}
                  name={"date_space[#{item_key(r.item)}]"} value={r.item[:space_id] || r.group_space}
                  spaces={@spaces} service_id={hd(r.item.service_ids)} />
                <small :if={r.minimum_minutes && DateTime.diff(finish, from, :second) < r.minimum_minutes * 60} class="window-length-note">{gettext("Интервал короче услуги. Для записи требуется %{minutes} мин.", minutes: r.minimum_minutes)}</small>
              </div>
              <% {tone, label} = review_status(r) %>
              <SaladUI.Badge.badge variant="outline" class="window-review-status" data-status={tone}>
                {label}
              </SaladUI.Badge.badge>
            </li>
          </ul>
          </form>
        </SaladUI.Card.card>
        <footer class="window-review-actions">
          <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="back-to-form" phx-target={@myself}>{gettext("Назад")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button :if={@available_count > 0 && (!@group || @available_count == length(@plan))}
            type="button" variant="primary" phx-click="apply" phx-target={@myself} phx-disable-with={gettext("Сохраняем…")}>
            {if @group, do: gettext("Применить"), else: gettext("Применить к доступным")} ({@available_count})
          </RitmicaWeb.WorkplaceControls.button>
        </footer>
      </section>
      <RitmicaWeb.WorkplaceControls.dialog :if={@date_month} id="window-date-dialog" class="work-card work-confirm window-date-dialog" phx-hook="GroupSheet" aria-labelledby="window-date-title" data-return-focus="window-date-trigger">
        <header class="studio-create-dialog-header"><h2 id="window-date-title">{gettext("Выбрать дату")}</h2>
          <SaladUI.Button.button variant="outline" type="button" class="ritmica-dialog-close" data-group-close aria-label={gettext("Закрыть")} phx-click="close-date" phx-target={@myself}><span class="work-sr-only">{gettext("Закрыть")}</span></SaladUI.Button.button>
        </header>
        <RitmicaWeb.MonthCalendar.calendar month={@date_month} days={MapSet.new([Date.from_iso8601!(@draft["date"])])} target={@myself}/>
      </RitmicaWeb.WorkplaceControls.dialog>
    </AdminFields.create_dialog>
    </div>
    """
  end
end
