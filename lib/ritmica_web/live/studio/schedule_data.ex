defmodule RitmicaWeb.WorkScheduleLive.ScheduleData do
  @moduledoc false
  alias RitmicaWeb.GroupsLive
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.{Organizations, Permissions, Scheduling, Spaces}
  alias Ritmica.Scheduling.{Calendar, Window, Windows, WorkScheduleFacts}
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

  alias Ritmica.{Organizations, Permissions, Scheduling, Spaces}
  alias Ritmica.Scheduling.{Calendar, Window, Windows, WorkScheduleFacts}
  alias RitmicaWeb.AdminFields

  defp localized_months_of_date(),
    do: [
      gettext("января"),
      gettext("февраля"),
      gettext("марта"),
      gettext("апреля"),
      gettext("мая"),
      gettext("июня"),
      gettext("июля"),
      gettext("августа"),
      gettext("сентября"),
      gettext("октября"),
      gettext("ноября"),
      gettext("декабря")
    ]

  def month_label(date), do: Enum.at(localized_months(), date.month - 1) <> " #{date.year}"

  def week_label(%{month: same, year: year} = first, %{month: same, year: year} = last),
    do: "#{first.day}–#{day_month(last)} #{year}"

  def week_label(%{year: year} = first, %{year: year} = last),
    do: "#{day_month(first)} – #{day_month(last)} #{year}"

  def week_label(first, last),
    do: "#{day_month(first)} #{first.year} – #{day_month(last)} #{last.year}"

  def day_month(date), do: "#{date.day} #{Enum.at(localized_months_of_date(), date.month - 1)}"

  @filter_params ~w(staff position specialization search availability activity sort space)
  @pro_url_exclusions ~w(search specialization)
  def exclusions, do: @pro_url_exclusions

  def load(actor, %{"org" => raw_org, "branch" => raw_branch} = params, staff_search) do
    org_id = AdminFields.id(raw_org)
    branch_id = AdminFields.id(raw_branch)

    with {:ok, organizations} <- Organizations.list_for_account(actor),
         %{id: ^org_id} = org <- Enum.find(organizations, &(&1.id == org_id)),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         true <-
           branches != [] || !Permissions.own_only?(org) || {:error, :staff_profile_required},
         %{id: ^branch_id} = branch <- Enum.find(branches, &(&1.id == branch_id)),
         {:ok, {performers, rules}} <- Scheduling.work_schedule(actor, org_id, branch_id) do
      now = DateTime.utc_now()
      today = Ritmica.Organizations.BranchTime.local_date(now, branch)
      anchor = parse_date(params["date"], today)
      month = parse_month(params["month"], anchor)
      view = if params["view"] == "week", do: "week", else: "month"
      pro? = org.mode == :pro
      mode = if pro? && params["mode"] == "actual", do: :actual, else: :plan
      params = if pro?, do: Map.drop(params, @pro_url_exclusions), else: params

      spaces =
        if mode == :actual do
          case Spaces.list_spaces(actor, org_id, branch_id) do
            {:ok, spaces} -> spaces
            _ -> []
          end
        else
          []
        end

      params =
        if Enum.any?(spaces, &(&1.id == AdminFields.id(params["space"]))),
          do: params,
          else: Map.delete(params, "space")

      query = Map.merge(Map.take(params, ~w(date month view mode journal)), filter_query(params))
      filters = filters(if pro?, do: Map.put(params, "search", staff_search), else: params)
      contact_search? = pro? and Permissions.available?(org, :manage)
      contact_matches = contact_matches(contact_search?, actor, org_id, branch_id, filters.search)
      periods = periods(month, anchor, view)
      days = Enum.flat_map(periods, & &1.days)
      filtered = filter_performers(performers, filters, contact_matches, pro?)
      date_range = Date.range(hd(days), List.last(days))
      people_ids = Enum.map(filtered, & &1.id)

      with {:ok, windows} <- schedule_windows(actor, org_id, branch_id, date_range, people_ids),
           {:ok, facts} <- schedule_facts(mode, actor, org_id, branch_id, people_ids, date_range) do
        by_person = Enum.group_by(windows, & &1.performer_id)

        cells =
          for person <- filtered, day <- days, into: %{} do
            {left, right} = Ritmica.Organizations.BranchTime.bounds(day, branch)

            exceptions =
              Enum.filter(
                Map.get(by_person, person.id, []),
                &(DateTime.before?(&1.starts_at, right) and DateTime.after?(&1.ends_at, left))
              )

            person_rules = Map.get(rules, person.id, [])
            intervals = Calendar.working(branch, day, person_rules, exceptions)

            manual_intervals =
              if mode == :actual and Windows.calculated?(org),
                do: Calendar.manual_session_intervals(branch, day, person_rules),
                else: []

            actual =
              actual_cell(
                mode,
                facts[{person.id, day}],
                intervals,
                exceptions,
                {left, right},
                manual_intervals
              )

            {{person.id, day},
             %{
               intervals: intervals,
               minutes: minutes(intervals),
               exceptions: exceptions != [],
               plan: plan_kind(person_rules, day, intervals),
               actual: actual
             }}
          end

        {:ok,
         %{
           org: org,
           branch: branch,
           branches: branches,
           spaces: spaces,
           pro?: pro?,
           can_edit?: Permissions.available?(org, :edit_schedule),
           can_book?:
             Permissions.available?(org, :book) and Permissions.available?(org, :journal),
           can_create_entry?: mode == :actual and GroupsLive.can_schedule?(org, :personal),
           performers: filter_activity(filtered, days, cells, mode, filters),
           all_performers: performers,
           days: days,
           periods: periods,
           cells: cells,
           month: month,
           today: today,
           now: now,
           anchor: anchor,
           view: view,
           mode: mode,
           filters: filters,
           contact_search?: contact_search?,
           journal_return: journal_return(org_id, branch_id, params["journal"]),
           query: query
         }}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp schedule_windows(_, _, _, _, []), do: {:ok, []}

  defp schedule_windows(actor, org, branch, dates, people),
    do: Ritmica.Scheduling.windows(actor, org, branch, dates, people, :schedule)

  defp schedule_facts(:plan, _, _, _, _, _), do: {:ok, %{}}
  defp schedule_facts(:actual, _, _, _, [], _), do: {:ok, %{}}

  defp schedule_facts(:actual, actor, org, branch, people, dates),
    do: Ritmica.Scheduling.work_schedule_facts(actor, org, branch, people, dates)

  defp actual_cell(:plan, _, _, _, _, _), do: nil

  defp actual_cell(:actual, facts, intervals, windows, {day_start, day_end}, manual_intervals) do
    left = DateTime.to_unix(day_start, :microsecond)
    right = DateTime.to_unix(day_end, :microsecond)

    closures =
      for %Window{kind: :closed, starts_at: from, ends_at: to} <- windows do
        {max(left, DateTime.to_unix(from, :microsecond)),
         min(right, DateTime.to_unix(to, :microsecond))}
      end

    WorkScheduleFacts.summarize(facts || [], intervals, closures, manual_intervals)
  end

  defp plan_kind(rules, day, intervals) do
    effective = Calendar.effective_rules(rules, day)

    cond do
      Enum.any?(effective, &(&1.kind == :closed)) -> :off
      Enum.any?(effective, &(&1.day == day && &1.kind == :shift)) -> :dated
      Enum.any?(effective, &(&1.kind == :shift)) or intervals != [] -> :weekly
      true -> :none
    end
  end

  defp filter_activity(people, days, cells, :plan, %{availability: value})
       when value in ["with", "without"] do
    Enum.filter(people, fn person ->
      Enum.any?(days, &(cells[{person.id, &1}].minutes > 0)) == (value == "with")
    end)
  end

  defp filter_activity(people, _days, _cells, :actual, %{activity: "", sort: "", space: nil}),
    do: people

  defp filter_activity(people, days, cells, :actual, filters) do
    counts =
      Map.new(people, fn person ->
        amounts =
          Enum.reduce(days, {0, 0}, fn day, {busy, free} ->
            fact = cells[{person.id, day}].actual
            {busy + fact.occupied_minutes, free + fact.free_minutes}
          end)

        {person.id, amounts}
      end)

    people
    |> Enum.filter(fn person ->
      {busy, free} = counts[person.id]

      (filters.activity != "busy" or busy > 0) and (filters.activity != "free" or free > 0) and
        (is_nil(filters.space) or
           Enum.any?(days, fn day ->
             Enum.any?(
               cells[{person.id, day}].actual.booked,
               &(&1.details.space_id == filters.space)
             )
           end))
    end)
    |> sort_actual(counts, filters.sort)
  end

  defp filter_activity(people, _, _, _, _), do: people

  defp sort_actual(people, counts, "busy"), do: Enum.sort_by(people, &(-elem(counts[&1.id], 0)))
  defp sort_actual(people, counts, "free"), do: Enum.sort_by(people, &(-elem(counts[&1.id], 1)))
  defp sort_actual(people, _counts, _), do: people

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
  def beginning_of_month(date), do: %{date | day: 1}

  defp periods(_, anchor, "week") do
    start = Date.add(anchor, 1 - Date.day_of_week(anchor))
    finish = Date.add(start, 6)

    [
      %{
        label: week_label(start, finish),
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

  def filters(params) do
    %{
      staff:
        case params["staff"] do
          value when is_binary(value) -> String.split(value, ",", trim: true)
          value when is_list(value) -> value
          _ -> []
        end,
      position: params["position"] || "",
      specialization: params["specialization"] || "",
      search: search_value(params["search"]),
      activity: if(params["activity"] in ["busy", "free"], do: params["activity"], else: ""),
      space: AdminFields.id(params["space"]),
      sort: if(params["sort"] in ["busy", "free"], do: params["sort"], else: ""),
      availability:
        if(params["availability"] in ["with", "without"], do: params["availability"], else: "")
    }
  end

  def visible_filter_keys(%{mode: :actual}), do: ~w(staff position search activity sort space)a
  def visible_filter_keys(_), do: ~w(staff position specialization search availability)a

  def active_filters?(data) do
    keys = visible_filter_keys(data)
    Map.take(data.filters, keys) != Map.take(filters(%{}), keys)
  end

  def filter_query(params) do
    params
    |> Map.take(@filter_params)
    |> Map.filter(fn
      {"staff", values} when is_list(values) -> Enum.all?(values, &is_binary/1)
      {_, value} -> is_binary(value)
    end)
    |> then(fn query ->
      if Map.has_key?(query, "search"),
        do: Map.update!(query, "search", &search_value/1),
        else: query
    end)
  end

  def search_value(value) when is_binary(value), do: String.slice(value, 0, 160) |> String.trim()
  def search_value(_), do: ""

  defp contact_matches(true, actor, org, branch, search) when search != "" do
    case Scheduling.work_schedule_contact_matches(actor, org, branch, search) do
      {:ok, ids} -> ids
      {:error, _} -> MapSet.new()
    end
  end

  defp contact_matches(_, _, _, _, _), do: MapSet.new()

  defp filter_performers(performers, filters, contact_matches, plan?) do
    search = search_name(filters.search, plan?)

    Enum.filter(performers, fn person ->
      (filters.staff == [] or to_string(person.id) in filters.staff) and
        (filters.position == "" or person.position == filters.position) and
        (filters.specialization == "" or person.specialization == filters.specialization) and
        (search == "" or String.contains?(search_name(person.name, plan?), search) or
           MapSet.member?(contact_matches, person.id))
    end)
  end

  defp search_name(name, true) do
    name |> String.normalize(:nfc) |> String.downcase() |> String.replace("ё", "е")
  end

  defp search_name(name, _), do: String.downcase(name)

  def minutes(intervals) do
    Enum.reduce(intervals, 0, fn {from, to}, sum -> sum + div(to - from, 60_000_000) end)
  end
end
