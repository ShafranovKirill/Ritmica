defmodule RitmicaWeb.WorkScheduleLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  alias Ritmica.{Organizations, Permissions, Scheduling, Workplace}
  alias Ritmica.Scheduling.Calendar
  alias RitmicaWeb.AdminFields

  defp localized_months(),
    do: [
      gettext("январь"),
      gettext("февраль"),
      gettext("март"),
      gettext("апрель"),
      gettext("май"),
      gettext("июнь"),
      gettext("июль"),
      gettext("август"),
      gettext("сентябрь"),
      gettext("октябрь"),
      gettext("ноябрь"),
      gettext("декабрь")
    ]

  defp localized_weekdays(),
    do: [
      gettext("Пн"),
      gettext("Вт"),
      gettext("Ср"),
      gettext("Чт"),
      gettext("Пт"),
      gettext("Сб"),
      gettext("Вс")
    ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, data: nil, error: nil, params: %{})}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(params: params) |> refresh()}
  end

  @impl true
  def handle_info(event, socket) when event in [:workplace_access_changed, :workday_saved],
    do: {:noreply, refresh(socket)}

  @impl true
  def handle_event("filter", params, socket) do
    cond do
      not authorized?(socket) ->
        {:noreply, redirect(socket, to: "/admin/sign-in")}

      is_nil(socket.assigns.data) ->
        {:noreply, socket}

      true ->
        values =
          socket.assigns.data.query
          |> Map.drop(~w(staff position specialization))
          |> Map.merge(
            Map.take(
              params,
              ~w(date month view staff position specialization)
            )
          )

        {:noreply, push_patch(socket, to: path(socket.assigns.data, values))}
    end
  end

  defp refresh(socket) do
    if authorized?(socket) do
      case load(socket.assigns.actor, socket.assigns.params) do
        {:ok, data} ->
          assign(socket, data: data, error: nil)

        {:error, :staff_profile_required} ->
          assign(socket,
            data: nil,
            error:
              gettext(
                "Для работы нужна активная карточка сотрудника в доступном вам филиале. Обратитесь к владельцу организации."
              )
          )

        {:error, _} ->
          assign(socket, data: nil, error: gettext("График недоступен."))
      end
    else
      redirect(socket, to: "/admin/sign-in")
    end
  end

  defp authorized?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "staff"))
  end

  defp load(actor, %{"org" => raw_org, "branch" => raw_branch} = params) do
    org_id = AdminFields.id(raw_org)
    branch_id = AdminFields.id(raw_branch)

    with {:ok, organizations} <- Organizations.list_for_account(actor),
         %{id: ^org_id} = org <- Enum.find(organizations, &(&1.id == org_id)),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         true <-
           branches != [] || !Permissions.own_only?(org) || {:error, :staff_profile_required},
         %{id: ^branch_id} = branch <- Enum.find(branches, &(&1.id == branch_id)),
         {:ok, {performers, rules}} <- Scheduling.work_schedule(actor, org_id, branch_id) do
      today = Calendar.local_date(DateTime.utc_now(), branch)
      anchor = parse_date(params["date"], today)
      month = parse_month(params["month"], anchor)
      view = if params["view"] == "week", do: "week", else: "month"
      periods = periods(month, anchor, view)
      days = Enum.flat_map(periods, & &1.days)
      filtered = filter_performers(performers, params)

      {:ok, windows} =
        Ritmica.Scheduling.Windows.list(
          actor,
          org_id,
          branch_id,
          Date.range(hd(days), List.last(days)),
          Enum.map(filtered, & &1.id),
          :schedule
        )

      by_person = Enum.group_by(windows, & &1.performer_id)

      cells =
        for person <- filtered, day <- days, into: %{} do
          {left, right} = Calendar.bounds(day, branch)

          exceptions =
            Enum.filter(
              Map.get(by_person, person.id, []),
              &(DateTime.before?(&1.starts_at, right) and DateTime.after?(&1.ends_at, left))
            )

          intervals = Calendar.working(branch, day, Map.get(rules, person.id, []), exceptions)

          {{person.id, day},
           %{intervals: intervals, minutes: minutes(intervals), exceptions: exceptions != []}}
        end

      {:ok,
       %{
         org: org,
         branch: branch,
         branches: branches,
         can_edit?: Permissions.available?(org, :edit_schedule),
         performers: filtered,
         all_performers: performers,
         days: days,
         periods: periods,
         cells: cells,
         month: month,
         today: today,
         anchor: anchor,
         view: view,
         filters: filters(params),
         journal_return: journal_return(org_id, branch_id, params["journal"]),
         query:
           Map.take(
             params,
             ~w(date month view staff position specialization journal)
           )
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp journal_return(org, branch, query) when is_binary(query) and byte_size(query) <= 4096,
    do:
      RitmicaWeb.JournalPaths.journal_path(
        org,
        branch,
        Map.take(URI.decode_query(query), RitmicaWeb.JournalPaths.filter_keys())
      )

  defp journal_return(_, _, _), do: nil

  defp parse_date(raw, fallback) when is_binary(raw) do
    case Date.from_iso8601(raw) do
      {:ok, date} -> date
      _ -> fallback
    end
  end

  defp parse_date(_, fallback), do: fallback

  defp parse_month(raw, fallback) when is_binary(raw) do
    with [year, month] <- String.split(raw, "-"),
         {year, ""} <- Integer.parse(year),
         {month, ""} <- Integer.parse(month),
         {:ok, date} <- Date.new(year, month, 1) do
      date
    else
      _ -> beginning_of_month(fallback)
    end
  end

  defp parse_month(_, fallback), do: beginning_of_month(fallback)
  defp beginning_of_month(date), do: %{date | day: 1}

  defp periods(_, anchor, "week") do
    start = Date.add(anchor, 1 - Date.day_of_week(anchor))

    [
      %{
        label: "#{Date.to_iso8601(start)} – #{Date.to_iso8601(Date.add(start, 6))}",
        days: Enum.map(0..6, &Date.add(start, &1))
      }
    ]
  end

  defp periods(month, _, "month") do
    [
      %{
        label: month_label(month),
        days: Enum.to_list(Date.range(month, Date.end_of_month(month)))
      }
    ]
  end

  defp filters(params) do
    %{
      staff:
        case params["staff"] do
          value when is_binary(value) -> String.split(value, ",", trim: true)
          value when is_list(value) -> value
          _ -> []
        end,
      position: params["position"] || "",
      specialization: params["specialization"] || ""
    }
  end

  defp filter_performers(performers, params) do
    filters = filters(params)

    Enum.filter(performers, fn person ->
      (filters.staff == [] or to_string(person.id) in filters.staff) and
        (filters.position == "" or person.position == filters.position) and
        (filters.specialization == "" or person.specialization == filters.specialization)
    end)
  end

  defp minutes(intervals) do
    Enum.reduce(intervals, 0, fn {from, to}, sum -> sum + div(to - from, 60_000_000) end)
  end

  defp path(data, params) do
    query =
      Map.merge(Map.take(data.query, ["journal"]), params)
      |> Enum.reject(fn {_key, value} -> value in [nil, "", []] end)
      |> Enum.map(fn {key, value} ->
        {key, if(is_list(value), do: Enum.join(value, ","), else: value)}
      end)
      |> URI.encode_query()

    base = "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/work-schedule"
    if query == "", do: base, else: base <> "?" <> query
  end

  defp selected_query(data, date) do
    Map.merge(data.query, %{"date" => Date.to_iso8601(date), "month" => month_value(date)})
  end

  defp view_path(data, "week") do
    date =
      if data.view == "month" and month_value(data.anchor) != month_value(data.month),
        do: data.month,
        else: data.anchor

    path(data, selected_query(data, date) |> Map.put("view", "week"))
  end

  defp view_path(data, "month") do
    date = if data.view == "week", do: data.anchor, else: data.month
    path(data, selected_query(data, date) |> Map.put("view", "month"))
  end

  defp period_path(%{view: "week"} = data, offset) do
    path(data, selected_query(data, Date.add(data.anchor, offset * 7)))
  end

  defp period_path(data, offset) do
    path(data, selected_query(data, Date.shift(data.month, month: offset)))
  end

  defp month_value(date), do: "#{date.year}-#{String.pad_leading(to_string(date.month), 2, "0")}"
  defp month_label(date), do: Enum.at(localized_months(), date.month - 1) <> " #{date.year}"
  defp weekday(date), do: Enum.at(localized_weekdays(), Date.day_of_week(date) - 1)

  defp human_minutes(minutes) when rem(minutes, 60) == 0,
    do: gettext("%{hours} ч.", hours: div(minutes, 60))

  defp human_minutes(minutes),
    do:
      gettext("%{hours} ч. %{minutes} мин.",
        hours: div(minutes, 60),
        minutes: rem(minutes, 60)
      )

  defp period_total(data, person, period) do
    cells = Enum.map(period.days, &data.cells[{person.id, &1}])
    {Enum.count(cells, &(&1.minutes > 0)), Enum.sum(Enum.map(cells, & &1.minutes))}
  end

  defp workers_on(data, day),
    do: Enum.count(data.performers, &(data.cells[{&1.id, day}].minutes > 0))

  defp interval_label({from, to}, branch) do
    start = from |> DateTime.from_unix!(:microsecond) |> DateTime.shift_zone!(branch.time_zone)
    finish = to |> DateTime.from_unix!(:microsecond) |> DateTime.shift_zone!(branch.time_zone)
    Elixir.Calendar.strftime(start, "%H:%M") <> "–" <> Elixir.Calendar.strftime(finish, "%H:%M")
  end

  defp profile_path(data, person),
    do: "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/staff/#{person.id}"

  defp staff_selection(%{filters: %{staff: []}}), do: gettext("Все сотрудники")

  defp staff_selection(%{filters: %{staff: [id]}, all_performers: people}) do
    Enum.find_value(people, gettext("Выбрано: %{count}", count: 1), fn person ->
      if to_string(person.id) == id, do: person.name
    end)
  end

  defp staff_selection(data), do: gettext("Выбрано: %{count}", count: length(data.filters.staff))

  defp unique_values(people, field) do
    people
    |> Enum.map(&Map.get(&1, field))
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="admin-screen work-schedule-screen">
      <div class="work-shell">
        <RitmicaWeb.WorkplaceSidebar.sidebar actor={@actor} work_token={@work_token}
          organization={@data && @data.org} branch={@data && @data.branch}
          branches={if @data, do: @data.branches, else: []}
          section={:work_schedule} day={@data && @data.month} />
        <div class="work-workspace">
      <RitmicaWeb.AdminFields.page_header title={gettext("График работы")} />

          <main class="work-main work-schedule-main">
            <p :if={@error} class="work-alert work-alert-error" role="alert">{@error}</p>
            <div :if={@data} class="schedule-content">
              <.link :if={@data.journal_return} navigate={@data.journal_return} class="work-button work-outline">{gettext("Вернуться в журнал")}</.link>
              <div id="schedule-controls" class="schedule-controls" phx-hook="ScheduleControls">
                <div id="schedule-period" class="work-schedule-toolbar">
                  <.link patch={period_path(@data, -1)} class="schedule-period-arrow" aria-label={if(@data.view == "week", do: gettext("Предыдущая неделя"), else: gettext("Предыдущий месяц"))}>‹</.link>
                  <span class="schedule-period-label" aria-live="polite"><span class="schedule-period-full">{hd(@data.periods).label}</span><span :if={@data.view == "week"} class="schedule-week-short">{Elixir.Calendar.strftime(hd(@data.days), "%d.%m")}–{Elixir.Calendar.strftime(List.last(@data.days), "%d.%m")}</span></span>
                  <.link patch={period_path(@data, 1)} class="schedule-period-arrow" aria-label={if(@data.view == "week", do: gettext("Следующая неделя"), else: gettext("Следующий месяц"))}>›</.link>
                  <.link patch={view_path(@data, "week")} class={["work-button", @data.view == "week" && "is-current"]}>{gettext("Неделя")}</.link>
                  <.link patch={view_path(@data, "month")} class={["work-button", @data.view == "month" && "is-current"]}>{gettext("Месяц")}</.link>
                </div>
                <SaladUI.Button.button type="button" id="schedule-filter-toggle" variant="outline"
                  class={["work-button work-outline schedule-filter-toggle", @data.filters != filters(%{}) && "has-filters"]}
                  aria-label={gettext("Фильтры")} aria-controls="schedule-filter-panel" {%{popovertarget: "schedule-filter-panel"}}>
                  <svg width="18" height="18" aria-hidden="true"><use href="/work-assets/vendor/lucide.svg#settings-2" /></svg>
                </SaladUI.Button.button>
                <div id="schedule-filter-panel" class="schedule-filter-panel" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("popover")}>
                  <RitmicaWeb.FilterBar.form id="schedule-filters" phx-change="filter" phx-submit="filter" class="work-schedule-filter-form">
                    <div class="work-field">
                      <label for="schedule-staff-trigger">{gettext("Сотрудники")}</label>
                      <SaladUI.Button.button id="schedule-staff-trigger" type="button" variant="outline" class="work-filter-period-trigger"
                        {%{popovertarget: "schedule-staff-list"}} aria-controls="schedule-staff-list">
                        <span>{staff_selection(@data)}</span>
                        <svg width="15" height="15" aria-hidden="true"><use href="/work-assets/vendor/lucide.svg#chevron-down" /></svg>
                      </SaladUI.Button.button>
                      <div id="schedule-staff-list" popover="auto" class="work-schedule-people" role="group" aria-label={gettext("Сотрудники")}>
                        <SaladUI.Label.label :for={person <- @data.all_performers}>
                          <RitmicaWeb.WorkplaceControls.checkbox name="staff[]" value={person.id} checked={to_string(person.id) in @data.filters.staff} />
                          <RitmicaWeb.StaffAvatar.avatar name={person.name} photo={person.thumbnail_data} />{person.name}
                        </SaladUI.Label.label>
                        <p :if={@data.all_performers == []}>{gettext("Нет сотрудников")}</p>
                      </div>
                    </div>
                    <RitmicaWeb.FilterBar.select id="schedule-filter-position" name="position" label={gettext("Должность")}
                      value={@data.filters.position} options={[{gettext("Все"), ""} | Enum.map(unique_values(@data.all_performers, :position), &{&1, &1})]} />
                    <% specializations = unique_values(@data.all_performers, :specialization) %>
                    <RitmicaWeb.FilterBar.select :if={specializations != [] || @data.filters.specialization != ""} id="schedule-filter-specialization" name="specialization" label={gettext("Специализация")}
                      value={@data.filters.specialization} options={[{gettext("Все"), ""} | Enum.map(specializations, &{&1, &1})]} />
                    <.link :if={@data.filters != filters(%{})} patch={path(@data, Map.take(@data.query, ~w(view date month)))}
                      class="work-button work-outline schedule-reset" aria-label={gettext("Сбросить")} data-tooltip={gettext("Сбросить")}><svg width="16" height="16" aria-hidden="true"><use href="/work-assets/vendor/lucide.svg#x" /></svg></.link>
                  </RitmicaWeb.FilterBar.form>
                </div>
              </div>
              <.live_component :if={@data.can_edit?} module={RitmicaWeb.SidebarStaff} id="schedule-day-editor" actor={@actor}
                work_token={@work_token} org={@data.org.id} branch={@data.branch}
                access={@data.org} performers={@data.performers} on_saved={:workday_saved} />
              <div class="work-schedule-table-wrap" id="schedule-grid" phx-hook="ScheduleGrid" data-period={hd(@data.days)}>
                <SaladUI.Table.table class="work-schedule-table">
                  <SaladUI.Table.table_header>
                    <SaladUI.Table.table_row>
                      <SaladUI.Table.table_head {%{scope: "col", rowspan: "2"}}>{gettext("Сотрудники")} <small>{length(@data.performers)}</small></SaladUI.Table.table_head>
                      <SaladUI.Table.table_head :for={period <- @data.periods} {%{scope: "colgroup", colspan: length(period.days) + 1}}>{period.label}</SaladUI.Table.table_head>
                    </SaladUI.Table.table_row>
                    <SaladUI.Table.table_row>
                      <%= for period <- @data.periods do %>
                        <SaladUI.Table.table_head :for={day <- period.days} aria-current={if day == @data.today, do: "date"} {%{scope: "col"}}>
                          <b>{day.day}</b><span>{weekday(day)}</span>
                          <small>{workers_on(@data, day)}</small>
                        </SaladUI.Table.table_head>
                        <SaladUI.Table.table_head {%{scope: "col"}} class="work-schedule-total-heading">{gettext("Всего")}</SaladUI.Table.table_head>
                      <% end %>
                    </SaladUI.Table.table_row>
                  </SaladUI.Table.table_header>
                  <SaladUI.Table.table_body>
                    <SaladUI.Table.table_row :for={person <- @data.performers}>
                      <SaladUI.Table.table_head {%{scope: "row"}}>
                        <.link :if={!Permissions.own_only?(@data.org)} navigate={profile_path(@data, person)}><span class="staff-person-label"><RitmicaWeb.StaffAvatar.avatar name={person.name} photo={person.thumbnail_data} />{person.name}</span></.link>
                        <span :if={Permissions.own_only?(@data.org)} class="staff-person-label"><RitmicaWeb.StaffAvatar.avatar name={person.name} photo={person.thumbnail_data} />{person.name}</span>
                        <small :if={person.position}>{person.position}</small>
                      </SaladUI.Table.table_head>
                      <%= for period <- @data.periods do %>
                        <SaladUI.Table.table_cell :for={day <- period.days}>
                          <% cell = @data.cells[{person.id, day}] %>
                          <% trigger = "schedule-cell-#{person.id}-#{day}" %>
                          <SaladUI.Button.button :if={@data.can_edit?} id={trigger} type="button" variant="outline" aria-haspopup="dialog"
                            phx-click="open" phx-target="#schedule-day-editor-actions" phx-value-person={person.id}
                            phx-value-mode={if cell.minutes > 0, do: "edit", else: "add_day"} phx-value-day={day} phx-value-trigger={trigger}
                            class={if cell.minutes > 0, do: "work-schedule-shift", else: "work-schedule-empty"}
                            data-tooltip={if cell.minutes > 0, do: Enum.map_join(cell.intervals, ", ", &interval_label(&1, @data.branch))}
                            aria-label={gettext("%{person_name}, %{value2}: %{value3}", person_name: person.name, value2: Date.to_iso8601(day), value3: if(cell.minutes > 0, do: Enum.map_join(cell.intervals, ", ", &interval_label(&1, @data.branch)) <> ", " <> human_minutes(cell.minutes), else: gettext("нет смены")))}>
                            <%= if cell.minutes > 0 do %>
                              <span class="work-schedule-shift-mark" aria-hidden="true">{if rem(cell.minutes, 60) == 0, do: gettext("%{hours} ч", hours: div(cell.minutes, 60)), else: "#{div(cell.minutes, 60)}:#{String.pad_leading(to_string(rem(cell.minutes, 60)), 2, "0")}"}</span>
                            <% else %>+<% end %>
                          </SaladUI.Button.button>
                          <.link :if={cell.exceptions} class="work-inline-link" navigate={RitmicaWeb.JournalPaths.journal_path(@data.org.id,@data.branch.id,%{"mode"=>"windows","day"=>day,"staff"=>to_string(person.id)})}>{gettext("Есть исключения")}</.link>
                          <span :if={!@data.can_edit?}>{if cell.minutes > 0, do: human_minutes(cell.minutes), else: "—"}</span>
                        </SaladUI.Table.table_cell>
                        <% {worked_days, worked_minutes} = period_total(@data, person, period) %>
                        <SaladUI.Table.table_cell class="work-schedule-person-total"><b>{worked_days} {gettext("дн.")}</b><span>{human_minutes(worked_minutes)}</span></SaladUI.Table.table_cell>
                      <% end %>
                    </SaladUI.Table.table_row>
                    <SaladUI.Table.table_row :if={@data.performers == []}>
                      <SaladUI.Table.table_cell {%{colspan: length(@data.days) + length(@data.periods) + 1}} class="work-schedule-none">{gettext("По выбранным фильтрам сотрудников нет.")}</SaladUI.Table.table_cell>
                    </SaladUI.Table.table_row>
                  </SaladUI.Table.table_body>
                </SaladUI.Table.table>
              </div>
            </div>
          </main>
        </div>
      </div>
    </div>
    """
  end
end
