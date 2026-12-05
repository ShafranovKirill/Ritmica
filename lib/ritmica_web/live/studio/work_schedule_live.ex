defmodule RitmicaWeb.WorkScheduleLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false
  import Ecto.Query

  alias Ritmica.{Catalog, Organizations, Repo, Workplace}
  alias Ritmica.Scheduling.{Calendar, Rule}
  alias RitmicaWeb.{AdminFields, StudioLive}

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
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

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
          |> Map.drop(~w(staff position specialization archived dismissed schedule))
          |> Map.merge(
            Map.take(
              params,
              ~w(date month view staff position specialization archived dismissed schedule)
            )
          )

        {:noreply, push_patch(socket, to: path(socket.assigns.data, values))}
    end
  end

  def handle_event("go-date", params, socket) do
    cond do
      not authorized?(socket) ->
        {:noreply, redirect(socket, to: "/admin/sign-in")}

      is_nil(socket.assigns.data) ->
        {:noreply, socket}

      true ->
        data = socket.assigns.data

        selected =
          if data.view == "week",
            do: parse_date(params["date"], data.anchor),
            else: parse_month(params["month"], data.month)

        {:noreply, push_patch(socket, to: path(data, selected_query(data, selected)))}
    end
  end

  defp refresh(socket) do
    if authorized?(socket) do
      case load(socket.assigns.actor, socket.assigns.params) do
        {:ok, data} -> assign(socket, data: data, error: nil)
        {:error, _} -> assign(socket, data: nil, error: gettext("График недоступен."))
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
         %{id: ^org_id, role: role} = org when role in [:owner, :admin] <-
           Enum.find(organizations, &(&1.id == org_id)),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         %{id: ^branch_id} = branch <- Enum.find(branches, &(&1.id == branch_id)),
         {:ok, performers} <- Catalog.branch_performers(actor, org_id, branch_id),
         {:ok, rules} <- load_rules(org_id, branch_id, performers) do
      today = Calendar.local_date(DateTime.utc_now(), branch)
      anchor = parse_date(params["date"], today)
      month = parse_month(params["month"], anchor)
      view = if params["view"] == "week", do: "week", else: "month"
      periods = periods(month, anchor, view)
      days = Enum.flat_map(periods, & &1.days)
      filtered = filter_performers(performers, rules, branch, days, params)

      cells =
        for person <- filtered, day <- days, into: %{} do
          intervals = Calendar.working(branch, day, rules[person.id])
          {{person.id, day}, %{intervals: intervals, minutes: minutes(intervals)}}
        end

      {:ok,
       %{
         org: org,
         branch: branch,
         branches: branches,
         performers: filtered,
         all_performers: performers,
         days: days,
         periods: periods,
         cells: cells,
         month: month,
         anchor: anchor,
         view: view,
         filters: filters(params),
         query:
           Map.take(
             params,
             ~w(date month view staff position specialization archived dismissed schedule)
           )
       }}
    else
      _ -> {:error, :forbidden}
    end
  end

  # The branch and all performer IDs have already been checked through scoped APIs.
  defp load_rules(org, branch, performers) do
    ids = Enum.map(performers, & &1.id)

    rules =
      Repo.all(
        from(r in Rule,
          where: r.organization_id == ^org and r.branch_id == ^branch and r.performer_id in ^ids
        )
      )

    {:ok, Map.merge(Map.new(ids, &{&1, []}), Enum.group_by(rules, & &1.performer_id))}
  end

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
    next = Date.add(Date.end_of_month(month), 1)

    for first <- [month, next] do
      %{
        label: month_label(first),
        days: Enum.to_list(Date.range(first, Date.end_of_month(first)))
      }
    end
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
      specialization: params["specialization"] || "",
      archived: params["archived"] || "current",
      dismissed: params["dismissed"] || "current",
      schedule: params["schedule"] || "all"
    }
  end

  defp filter_performers(performers, rules, branch, days, params) do
    filters = filters(params)

    Enum.filter(performers, fn person ->
      (filters.staff == [] or to_string(person.id) in filters.staff) and
        (filters.position == "" or person.position == filters.position) and
        (filters.specialization == "" or person.specialization == filters.specialization) and
        state_match?(person.archived, filters.archived) and
        state_match?(person.dismissed, filters.dismissed) and
        schedule_match?(rules[person.id], branch, days, filters.schedule)
    end)
  end

  defp state_match?(_, "all"), do: true
  defp state_match?(value, "yes"), do: value == true
  defp state_match?(value, _), do: value != true

  defp schedule_match?(_, _, _, "all"), do: true

  defp schedule_match?(rules, branch, days, selection) do
    active =
      Enum.any?(days, fn day ->
        Calendar.working(branch, day, rules) != []
      end)

    if selection == "yes", do: active, else: !active
  end

  defp minutes(intervals) do
    Enum.reduce(intervals, 0, fn {from, to}, sum -> sum + div(to - from, 60_000_000) end)
  end

  defp path(data, params) do
    query =
      params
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
    date = if data.view == "month", do: data.month, else: data.anchor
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

  defp today_path(data) do
    path(data, selected_query(data, Calendar.local_date(DateTime.utc_now(), data.branch)))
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

  defp editor_path(data, person, day) do
    StudioLive.path(data.org.id, "schedule", data.branch.id, %{
      "performer" => person.id,
      "day" => day
    })
  end

  defp profile_path(data, person),
    do: "/admin/organizations/#{data.org.id}/branches/#{data.branch.id}/staff/#{person.id}"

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
            <div :if={@data}>
                <details class="work-schedule-filters" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
                  <summary class="work-button work-outline">{gettext("Фильтры")}</summary>
                  <form phx-change="filter" class="work-schedule-filter-form">
                    <input type="hidden" name="month" value={month_value(@data.month)} />
                    <input type="hidden" name="date" value={@data.anchor} />
                    <input type="hidden" name="view" value={@data.view} />
                    <fieldset><legend>{gettext("Сотрудники и должности")}</legend>
                      <div class="work-schedule-people">
                        <SaladUI.Label.label :for={person <- @data.all_performers}>
                          <RitmicaWeb.WorkplaceControls.checkbox name="staff[]" value={person.id}
                            checked={to_string(person.id) in @data.filters.staff} />{person.name}
                        </SaladUI.Label.label>
                      </div>
                      <SaladUI.Label.label>{gettext("Должность")}<RitmicaWeb.WorkplaceControls.native_select name="position">
                        <option value="">{gettext("Все")}</option>
                        <option :for={value <- unique_values(@data.all_performers, :position)} value={value}
                          selected={@data.filters.position == value}>{value}</option>
                      </RitmicaWeb.WorkplaceControls.native_select></SaladUI.Label.label>
                    </fieldset>
                    <SaladUI.Label.label>{gettext("Специализации")}<RitmicaWeb.WorkplaceControls.native_select name="specialization">
                      <option value="">{gettext("Не выбраны")}</option>
                      <option :for={value <- unique_values(@data.all_performers, :specialization)} value={value}
                        selected={@data.filters.specialization == value}>{value}</option>
                    </RitmicaWeb.WorkplaceControls.native_select></SaladUI.Label.label>
                    <SaladUI.Label.label>{gettext("Удаленные / Неудаленные")}<RitmicaWeb.WorkplaceControls.native_select name="archived">
                      <option value="current" selected={@data.filters.archived == "current"}>{gettext("Неудаленные")}</option>
                      <option value="yes" selected={@data.filters.archived == "yes"}>{gettext("Удаленные")}</option>
                      <option value="all" selected={@data.filters.archived == "all"}>{gettext("Все")}</option>
                    </RitmicaWeb.WorkplaceControls.native_select></SaladUI.Label.label>
                    <SaladUI.Label.label>{gettext("Уволенные / Неуволенные")}<RitmicaWeb.WorkplaceControls.native_select name="dismissed">
                      <option value="current" selected={@data.filters.dismissed == "current"}>{gettext("Неуволенные")}</option>
                      <option value="yes" selected={@data.filters.dismissed == "yes"}>{gettext("Уволенные")}</option>
                      <option value="all" selected={@data.filters.dismissed == "all"}>{gettext("Все")}</option>
                    </RitmicaWeb.WorkplaceControls.native_select></SaladUI.Label.label>
                    <SaladUI.Label.label>{gettext("Есть график / Нет графика")}<RitmicaWeb.WorkplaceControls.native_select name="schedule">
                      <option value="all" selected={@data.filters.schedule == "all"}>{gettext("Все")}</option>
                      <option value="yes" selected={@data.filters.schedule == "yes"}>{gettext("Есть график")}</option>
                      <option value="no" selected={@data.filters.schedule == "no"}>{gettext("Нет графика")}</option>
                    </RitmicaWeb.WorkplaceControls.native_select></SaladUI.Label.label>
                  </form>
                </details>
              <div class="work-schedule-toolbar">
                <.link patch={period_path(@data, -1)} class="work-button work-outline" aria-label={if(@data.view == "week", do: gettext("Предыдущая неделя"), else: gettext("Предыдущий месяц"))}>‹</.link>
                <strong>{if @data.view == "week", do: hd(@data.periods).label, else: month_label(@data.month)}</strong>
                <.link patch={period_path(@data, 1)} class="work-button work-outline" aria-label={if(@data.view == "week", do: gettext("Следующая неделя"), else: gettext("Следующий месяц"))}>›</.link>
                <form phx-change="go-date" class="work-schedule-date">
                  <SaladUI.Input.input :if={@data.view == "week"} type="date" name="date" value={@data.anchor} aria-label={gettext("Выбрать дату")} />
                  <SaladUI.Input.input :if={@data.view == "month"} type="month" name="month" value={month_value(@data.month)} aria-label={gettext("Выбрать месяц")} />
                </form>
                <.link patch={today_path(@data)} class="work-button work-outline">{gettext("Сегодня")}</.link>
                <.link patch={view_path(@data, "week")} class={["work-button", @data.view == "week" && "is-current"]}>{gettext("Неделя")}</.link>
                <.link patch={view_path(@data, "month")} class={["work-button", @data.view == "month" && "is-current"]}>{gettext("Месяц")}</.link>
              </div>
              <div class="work-schedule-table-wrap">
                <SaladUI.Table.table class="work-schedule-table">
                  <SaladUI.Table.table_header>
                    <SaladUI.Table.table_row>
                      <SaladUI.Table.table_head {%{scope: "col", rowspan: "2"}}>{gettext("Сотрудники")} <small>{length(@data.performers)}</small></SaladUI.Table.table_head>
                      <SaladUI.Table.table_head :for={period <- @data.periods} {%{scope: "colgroup", colspan: length(period.days) + 1}}>{period.label}</SaladUI.Table.table_head>
                    </SaladUI.Table.table_row>
                    <SaladUI.Table.table_row>
                      <%= for period <- @data.periods do %>
                        <SaladUI.Table.table_head :for={day <- period.days} {%{scope: "col"}}>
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
                        <.link navigate={profile_path(@data, person)}>{person.name}</.link>
                        <small :if={person.position}>{person.position}</small>
                      </SaladUI.Table.table_head>
                      <%= for period <- @data.periods do %>
                        <SaladUI.Table.table_cell :for={day <- period.days}>
                          <% cell = @data.cells[{person.id, day}] %>
                          <.link navigate={editor_path(@data, person, day)}
                            class={if cell.minutes > 0, do: "work-schedule-shift", else: "work-schedule-empty"}
                            data-tooltip={if cell.minutes > 0, do: Enum.map_join(cell.intervals, ", ", &interval_label(&1, @data.branch))}
                            aria-label={gettext("%{person_name}, %{value2}: %{value3}", person_name: person.name, value2: Date.to_iso8601(day), value3: if(cell.minutes > 0, do: Enum.map_join(cell.intervals, ", ", &interval_label(&1, @data.branch)) <> ", " <> human_minutes(cell.minutes), else: gettext("нет смены")))}>
                            <%= if cell.minutes > 0 do %>
                              <span class="work-schedule-shift-mark" aria-hidden="true"></span>
                            <% else %>+<% end %>
                          </.link>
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
