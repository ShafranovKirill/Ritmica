defmodule Ritmica.Scheduling.Calendar do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.Repo
  alias Ritmica.Scheduling.{Occupancy, Rule, Window}

  def local_date(datetime, branch),
    do: datetime |> DateTime.shift_zone!(branch.time_zone) |> DateTime.to_date()

  def local_times(day, time, branch) do
    case DateTime.new(day, time, branch.time_zone) do
      {:ok, dt} -> [utc(dt)]
      {:ambiguous, first, second} -> [utc(first), utc(second)]
      {:gap, _, _} -> []
    end
  end

  def bounds(day, branch) do
    {boundary(day, ~T[00:00:00], branch), boundary(Date.add(day, 1), ~T[00:00:00], branch)}
  end

  def before?(left, right), do: DateTime.compare(left, right) == :lt

  def allowed_start?(starts_at, branch, now) do
    day = local_date(starts_at, branch)
    today = local_date(now, branch)
    local = DateTime.shift_zone!(starts_at, branch.time_zone)

    Date.diff(day, today) in 0..branch.booking_horizon_days and
      not before?(starts_at, DateTime.add(now, branch.booking_notice_minutes, :minute)) and
      rem(local.hour * 60 + local.minute, branch.booking_step_minutes) == 0 and
      local.second == 0 and elem(local.microsecond, 0) == 0
  end

  def in_booking_window?(starts_at, branch, now) do
    Date.diff(local_date(starts_at, branch), local_date(now, branch)) in 0..branch.booking_horizon_days and
      not before?(starts_at, DateTime.add(now, branch.booking_notice_minutes, :minute))
  end

  def occupied_span(starts_at, ends_at, terms) do
    {DateTime.add(starts_at, -terms.buffer_before_minutes, :minute),
     DateTime.add(ends_at, terms.buffer_after_minutes, :minute)}
  end

  def fits?(branch, {starts_at, ends_at}, intervals_for_day) do
    last = local_date(DateTime.add(ends_at, -1, :microsecond), branch)

    Enum.all?(Date.range(local_date(starts_at, branch), last), fn day ->
      {left, right} = bounds(day, branch)
      required = {max(us(starts_at), us(left)), min(us(ends_at), us(right))}

      case required do
        {from, to} when from >= to -> true
        {from, to} -> Enum.any?(intervals_for_day.(day), fn {a, b} -> a <= from and b >= to end)
      end
    end)
  end

  def free(branch, performer_id, day, ignored_occupancy \\ 0) do
    free_windows(branch, [performer_id], Date.range(day, day), ignored_occupancy)[
      {performer_id, day}
    ]
  end

  def free_windows(branch, performers, days, ignored_occupancy \\ 0) do
    Map.new(schedule_windows(branch, performers, days, ignored_occupancy), fn {key, intervals} ->
      {key, intervals.free}
    end)
  end

  def schedule_windows(branch, performers, days, ignored_occupancy \\ 0)
  def schedule_windows(_, [], _, _), do: %{}

  def schedule_windows(
        branch,
        performers,
        %Date.Range{first: first, last: last} = days,
        ignored_occupancy
      ) do
    {from, _} = bounds(first, branch)
    {_, to} = bounds(last, branch)
    rule_days = Date.range(Date.add(first, -1), last)
    weekdays = rule_days |> Enum.map(&Date.day_of_week/1) |> Enum.uniq()
    opts = [prefix: Ecto.get_meta(branch, :prefix)]

    rules =
      Repo.all(
        from(r in Rule,
          where:
            r.organization_id == ^branch.organization_id and r.branch_id == ^branch.id and
              r.performer_id in ^performers and
              ((r.day >= ^rule_days.first and r.day <= ^last) or r.weekday in ^weekdays)
        ),
        opts
      )
      |> Enum.group_by(& &1.performer_id)

    windows =
      Window.overlapping(branch, performers, {from, to}) |> Enum.group_by(& &1.performer_id)

    occupied =
      Repo.all(
        from(o in Occupancy,
          where:
            o.organization_id == ^branch.organization_id and o.performer_id in ^performers and
              o.active and o.id != ^ignored_occupancy and
              fragment(
                "tsrange(?, ?, '[)') && tsrange(?, ?, '[)')",
                o.starts_at,
                o.ends_at,
                type(^from, :utc_datetime_usec),
                type(^to, :utc_datetime_usec)
              ),
          select: {o.performer_id, o.starts_at, o.ends_at}
        ),
        opts
      )
      |> Enum.group_by(&elem(&1, 0), fn {_, starts, ends} -> {starts, ends} end)

    for id <- performers, day <- days, into: %{} do
      {shifts, breaks} =
        shift_intervals(branch, day, Map.get(rules, id, []), Map.get(windows, id, []))

      working = subtract(shifts, Enum.map(breaks, &elem(&1, 2)))

      {{id, day},
       %{
         working: working,
         free: subtract(working, Map.get(occupied, id, [])),
         breaks: shifts |> break_segments(breaks) |> merged_breaks()
       }}
    end
  end

  @doc false
  def working(branch, day, rules, windows \\ []) do
    {shifts, breaks} = shift_intervals(branch, day, rules, windows)
    subtract(shifts, Enum.map(breaks, &elem(&1, 2)))
  end

  def break_occurrences(branch, day, rules, {start, finish} = interval) do
    {shifts, breaks} = shift_intervals(branch, day, rules)
    segments = break_segments(shifts, breaks)

    if interval in merged_breaks(segments) do
      occurrences =
        for {{left, right}, occurrence} <- segments,
            left < finish and right > start,
            do: occurrence

      {:ok, Enum.uniq(occurrences)}
    else
      {:error, :not_found}
    end
  end

  defp break_segments(shifts, breaks) do
    for {a, b} <- shifts,
        {rule, date, {from, to}} <- breaks,
        left = max(a, us(from)),
        right = min(b, us(to)),
        left < right,
        do: {{left, right}, {rule, date}}
  end

  defp merged_breaks(segments), do: segments |> Enum.map(&elem(&1, 0)) |> merge()

  defp shift_intervals(branch, day, rules, windows \\ []) do
    days = [Date.add(day, -1), day]
    {from, to} = bounds(day, branch)

    dated_shift? =
      branch.schedule_mode == :pro and
        Enum.any?(rules, &(&1.day == day and &1.kind in [:shift, :closed]))

    intervals =
      for date <- days,
          rule <- effective_rules(rules, date),
          not (dated_shift? and date != day and is_nil(rule.day)),
          do: {rule, date, interval(rule, date, branch)}

    closures = for {%{kind: :closed}, _, interval} <- intervals, do: interval
    breaks = for {%{kind: :break}, _, _} = occurrence <- intervals, do: occurrence

    active_shifts =
      for({%{kind: :shift}, _, interval} <- intervals, do: interval)
      |> Enum.map(fn {a, b} -> {max(us(from), us(a)), min(us(to), us(b))} end)
      |> Enum.filter(fn {a, b} -> a < b end)
      |> merge()
      |> subtract(closures)

    additions =
      for w <- windows,
          w.kind != :closed,
          left = max(us(from), us(w.starts_at)),
          right = min(us(to), us(w.ends_at)),
          left < right,
          do: {left, right}

    cuts = for w <- windows, w.kind == :closed, do: {w.starts_at, w.ends_at}

    source =
      case branch.schedule_mode do
        :master -> subtract(merge(additions), closures)
        :pro -> intersect_hours(active_shifts, branch, day)
        nil -> merge(active_shifts ++ additions)
      end

    {subtract(source, cuts), breaks}
  end

  defp intersect_hours(shifts, branch, day) do
    for {left, right} <- branch_hours(branch, day),
        {a, b} <- shifts,
        max(a, left) < min(b, right),
        do: {max(a, left), min(b, right)}
  end

  defp branch_hours(branch, day) do
    case Ritmica.Organizations.Branch.hours_on(branch, day) do
      nil ->
        []

      hours ->
        left = us(boundary(day, Time.from_iso8601!(hours["from"] <> ":00"), branch))
        right = us(boundary(day, Time.from_iso8601!(hours["to"] <> ":00"), branch, :end))
        [{left, right}]
    end
  end

  def manual_session_fits?(branch, span, rules) do
    fits?(branch, span, &manual_session_intervals(branch, &1, rules))
  end

  def manual_session_intervals(branch, day, rules) do
    if workday_available?(rules, day) do
      breaks =
        for date <- [Date.add(day, -1), day],
            rule <- effective_rules(rules, date),
            rule.kind == :break,
            do: interval(rule, date, branch)

      subtract(branch_hours(branch, day), breaks)
    else
      []
    end
  end

  def workday_available?(rules, day) do
    not Enum.any?(effective_rules(rules, day), &(&1.kind == :closed))
  end

  @doc false
  def effective_rules(rules, day) do
    {exceptions, dated} =
      rules |> Enum.filter(&(&1.day == day)) |> Enum.split_with(&(&1.kind == :skip_break))

    if Enum.any?(dated, &(&1.kind in [:closed, :shift])) do
      dated
    else
      skipped = MapSet.new(exceptions, & &1.source_rule_id)
      weekday = Date.day_of_week(day)
      weekly = Enum.filter(rules, &(&1.weekday == weekday && !MapSet.member?(skipped, &1.id)))
      weekly ++ dated
    end
  end

  defp interval(%Rule{kind: :closed}, day, branch), do: bounds(day, branch)

  defp interval(rule, day, branch) do
    end_day =
      if Time.compare(rule.ends_at, rule.starts_at) == :gt, do: day, else: Date.add(day, 1)

    {boundary(day, rule.starts_at, branch), boundary(end_day, rule.ends_at, branch, :end)}
  end

  defp boundary(day, time, branch, edge \\ :start) do
    case DateTime.new(day, time, branch.time_zone) do
      {:ok, dt} -> utc(dt)
      {:ambiguous, first, second} -> utc(if edge == :start, do: first, else: second)
      {:gap, _, first_valid} -> utc(first_valid)
    end
  end

  defp subtract(shifts, cuts) do
    Enum.reduce(cuts, shifts, fn {left, right}, free ->
      left = us(left)
      right = us(right)

      Enum.flat_map(free, fn {a, b} ->
        if right <= left or right <= a or b <= left do
          [{a, b}]
        else
          Enum.filter([{a, min(b, left)}, {max(a, right), b}], fn {x, y} -> x < y end)
        end
      end)
    end)
  end

  defp merge(ranges) do
    ranges
    |> Enum.sort()
    |> Enum.reduce([], fn
      {a, b}, [{x, y} | rest] when a <= y -> [{x, max(b, y)} | rest]
      range, acc -> [range | acc]
    end)
    |> Enum.reverse()
  end

  def utc(dt), do: dt |> DateTime.shift_zone!("Etc/UTC") |> DateTime.add(0, :microsecond)
  defp us(dt), do: DateTime.to_unix(dt, :microsecond)
end
