defmodule Ritmica.Scheduling.BookingWeek do
  @moduledoc false

  alias Ritmica.Scheduling.{
    Calendar,
    OnlineHours,
    PersonalSlots,
    Projection,
    Scope,
    Window
  }

  def read(org, branch_id, service, performer, week, day, starts_at, now \\ DateTime.utc_now()) do
    read_scoped(org, branch_id, service, performer, week, day, starts_at, :classic, nil, now)
  end

  def read_scoped(
        org,
        branch_id,
        service,
        performer,
        week,
        day,
        starts_at,
        scope,
        allowed,
        now \\ DateTime.utc_now()
      ) do
    with {:ok, branch} <- Scope.branch(:public, org, branch_id) do
      rows =
        for {offer, policy} <- Ritmica.Catalog.week_offers(branch, service, performer, scope),
            offer.service_type != "group",
            is_nil(allowed) or MapSet.member?(allowed, {offer.service_id, offer.performer_id}),
            do: {offer, policy}

      today = Calendar.local_date(now, branch)
      first = week || today
      selected = day || first

      groups =
        policies(branch, rows, service)
        |> Enum.filter(fn {policy, _} ->
          Date.diff(first, today) in 0..policy.booking_horizon_days and
            Date.diff(selected, first) in 0..6 and
            Date.diff(selected, today) <= policy.booking_horizon_days
        end)

      results =
        batch(branch, groups, now, true, fn last ->
          if starts_at,
            do: Date.range(selected, selected),
            else: Date.range(first, Enum.min([Date.add(first, 6), last], Date))
        end)
        |> Enum.map(fn {policy, entries, context, fixed, _} ->
          read_policy(policy, entries, first, selected, starts_at, today, context, fixed)
        end)

      merge_results(results, starts_at)
    end
  end

  @doc "Content version of allowed pairs and start rules from a scoped week_offers batch."
  @spec offer_version([{map(), map()}]) :: map()
  def offer_version(rows) do
    Map.new(rows, fn {offer, policy} ->
      {{offer.service_id, offer.performer_id},
       {offer.service_type, offer.unified, offer.duration_minutes, offer.buffer_before_minutes,
        offer.buffer_after_minutes, policy}}
    end)
  end

  defp policies(branch, [], service), do: [{Ritmica.Catalog.booking_policy(branch, service), []}]

  defp policies(%{schedule_mode: nil} = branch, rows, nil),
    do: [{branch, Enum.map(rows, &elem(&1, 0))}]

  defp policies(branch, rows, _) do
    rows
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> Enum.map(fn {policy, entries} -> {Map.merge(branch, policy), entries} end)
  end

  defp batch(_, [], _, _, _), do: []

  defp batch(branch, groups, now, public?, range) do
    offers = Enum.flat_map(groups, &elem(&1, 1))
    lock_readers(branch, offers)
    today = Calendar.local_date(now, branch)
    horizon = Enum.max_by(groups, fn {policy, _} -> policy.booking_horizon_days end) |> elem(0)
    dates = range.(Date.add(today, horizon.booking_horizon_days))
    context = window(branch, offers, dates, now, staff: !public?) |> Map.put(:staff, !public?)

    fixed =
      PersonalSlots.open(%{horizon | booking_notice_minutes: 0}, offers, dates, now, public?)
      |> Enum.group_by(&{&1.performer_id, &1.service_id})

    for {policy, entries} <- groups do
      personal =
        for entry <- entries,
            slot <- Map.get(fixed, {entry.performer_id, entry.service_id}, []),
            Calendar.in_booking_window?(slot.starts_at, policy, now),
            do: slot

      earliest = stamp(DateTime.add(now, policy.booking_notice_minutes, :minute))

      {policy, entries, %{context | earliest: earliest}, personal,
       range.(Date.add(today, policy.booking_horizon_days))}
    end
  end

  defp merge_results([], _), do: {:error, :invalid_selection}
  defp merge_results([result], _), do: {:ok, result}

  defp merge_results(results, %DateTime{}),
    do: {:ok, results |> List.flatten() |> Enum.sort_by(&{&1.performer_id, &1.service_id})}

  defp merge_results([first | _] = results, nil) do
    times =
      results
      |> Enum.flat_map(& &1.times)
      |> Enum.group_by(& &1.starts_at)
      |> Enum.map(fn {start, entries} ->
        %{starts_at: start, count: Enum.sum(Enum.map(entries, & &1.count))}
      end)
      |> Enum.sort_by(& &1.starts_at, DateTime)

    days =
      results
      |> Enum.map(& &1.days)
      |> Enum.zip_with(fn entries ->
        %{
          hd(entries)
          | selectable: Enum.any?(entries, & &1.selectable),
            available: Enum.any?(entries, & &1.available)
        }
      end)

    {:ok,
     %{
       first
       | times: times,
         days: days,
         last_date: results |> Enum.map(& &1.last_date) |> Enum.max(Date)
     }}
  end

  @doc false
  def setup_options(branch, dates, now, scope) do
    {groups, individual} =
      Ritmica.Catalog.week_offers(branch, nil, :any, scope)
      |> Enum.split_with(fn {offer, _} -> offer.service_type == "group" end)

    first =
      batch(branch, individual_policies(branch, individual), now, false, fn last ->
        Date.range(dates.first, Enum.min([last, dates.last], Date))
      end)
      |> Enum.map(fn {policy, offers, context, fixed, days} ->
        fixed_start = fixed |> Enum.map(& &1.starts_at) |> Enum.min(DateTime, fn -> nil end)
        earliest(start_in_period(context, policy, offers, days), fixed_start)
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.min(DateTime, fn -> nil end)

    {groups, individual, first}
  end

  defp individual_policies(_, []), do: []
  defp individual_policies(branch, individual), do: policies(branch, individual, :setup)

  defp start_in_period(context, policy, offers, days) do
    Enum.find_value(days, fn day ->
      offers
      |> Enum.flat_map(fn offer ->
        starts(context, policy, offer.performer_id, day, nil)
        |> Enum.find(&fits_offer?(context, policy, offer.performer_id, &1, offer))
        |> List.wrap()
      end)
      |> Enum.min(DateTime, fn -> nil end)
    end)
  end

  defp earliest(nil, other), do: other
  defp earliest(other, nil), do: other
  defp earliest(first, second), do: Enum.min([first, second], DateTime)

  defp read_policy(branch, offers, first, day, starts_at, today, context, fixed) do
    last = Date.add(today, branch.booking_horizon_days)
    people = Enum.group_by(offers, & &1.performer_id)

    if starts_at do
      policy = Map.take(branch, [:time_zone, :cancellation_notice_minutes])

      options =
        for {person, own_offers} <- people,
            starts <- starts(context, branch, person, day, starts_at),
            offer <- own_offers,
            fits_offer?(context, branch, person, starts, offer) do
          Map.merge(
            offer,
            Map.merge(policy, %{
              starts_at: starts,
              ends_at: DateTime.add(starts, offer.duration_minutes, :minute)
            })
          )
        end

      fixed =
        for option <- fixed,
            DateTime.compare(option.starts_at, starts_at) == :eq,
            do: Map.merge(option, policy)

      (fixed ++ options)
      |> Enum.uniq_by(&{&1.performer_id, &1.service_id})
      |> Enum.sort_by(&{&1.performer_id, &1.service_id})
    else
      index(
        branch,
        context,
        people,
        Date.range(first, Date.add(first, 6)),
        day,
        today,
        last,
        fixed
      )
    end
  end

  defp index(branch, context, people, days, day, today, last, fixed) do
    fixed = Enum.group_by(fixed, &Calendar.local_date(&1.starts_at, branch))

    shapes =
      Enum.map(people, fn {person, offers} ->
        {person,
         Enum.frequencies_by(
           offers,
           &Map.take(&1, [
             :service_id,
             :duration_minutes,
             :buffer_before_minutes,
             :buffer_after_minutes
           ])
         )}
      end)

    times =
      Enum.reduce(shapes, %{}, fn {person, durations}, acc ->
        Enum.reduce(starts(context, branch, person, day, nil), acc, fn start, acc ->
          case count(context, branch, person, start, durations) do
            0 -> acc
            count -> Map.update(acc, start, count, &(&1 + count))
          end
        end)
      end)

    times =
      Enum.reduce(Map.get(fixed, day, []), times, fn option, acc ->
        Map.update(acc, option.starts_at, 1, &(&1 + 1))
      end)

    %{
      today: today,
      last_date: last,
      week_start: days.first,
      date: day,
      days:
        Enum.map(days, fn date ->
          selectable = Date.compare(date, last) != :gt

          available =
            selectable and
              if date == day do
                map_size(times) > 0
              else
                Map.has_key?(fixed, date) ||
                  Enum.any?(shapes, fn {person, durations} ->
                    Enum.any?(starts(context, branch, person, date, nil), fn start ->
                      Enum.any?(durations, fn {offer, _} ->
                        fits_offer?(context, branch, person, start, offer)
                      end)
                    end)
                  end)
              end

          %{date: date, selectable: selectable, available: available}
        end),
      times:
        times
        |> Enum.sort_by(fn {starts, _} -> stamp(starts) end)
        |> Enum.map(fn {starts, count} -> %{starts_at: starts, count: count} end)
    }
  end

  def nearby(org, branch_id, offered) do
    with {:ok, branch} <- Scope.branch(:public, org, branch_id) do
      now = DateTime.utc_now()
      today = Calendar.local_date(now, branch)

      rows =
        for {offer, _} = row <- Ritmica.Catalog.week_offers(branch, nil, :any, :public),
            offer.service_type != "group",
            MapSet.member?(offered, {offer.service_id, offer.performer_id}),
            do: row

      times =
        batch(branch, policies(branch, rows, nil), now, true, fn last ->
          Date.range(today, Enum.min([last, Date.add(today, 6)], Date))
        end)
        |> Enum.flat_map(fn {policy, entries, context, personal, dates} ->
          fixed = Enum.group_by(personal, & &1.performer_id, & &1.starts_at)

          for {person, own_offers} <- Enum.group_by(entries, & &1.performer_id) do
            choices =
              dates
              |> Stream.flat_map(&starts(context, policy, person, &1, nil))
              |> Stream.filter(fn start ->
                Enum.any?(own_offers, &fits_offer?(context, policy, person, start, &1))
              end)
              |> Enum.take(3)

            {person,
             (choices ++ Map.get(fixed, person, []))
             |> Enum.uniq()
             |> Enum.sort(DateTime)
             |> Enum.take(3)}
          end
        end)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {person, batches} ->
          {person,
           batches |> List.flatten() |> Enum.uniq() |> Enum.sort(DateTime) |> Enum.take(3)}
        end)

      {:ok, times}
    end
  end

  def journal_slots(branch, member, service, people, dates, allowed) do
    public? = not is_nil(allowed)

    rows =
      for {offer, _} = row <- Ritmica.Catalog.week_offers(branch, service, :any, member),
          offer.performer_id in people and offer.service_type != "group",
          not public? or MapSet.member?(allowed, {offer.service_id, offer.performer_id}),
          do: row

    now = DateTime.utc_now()
    today = Calendar.local_date(now, branch)

    groups =
      policies(branch, rows, nil)
      |> Enum.filter(fn {policy, _} ->
        Date.diff(dates.first, today) <= policy.booking_horizon_days and
          Date.compare(dates.last, today) != :lt
      end)

    for {policy, entries, context, fixed, days} <-
          batch(branch, groups, now, public?, fn last ->
            Date.range(Enum.max([today, dates.first], Date), Enum.min([last, dates.last], Date))
          end),
        slot <- calculate(context, policy, entries, days, today, fixed),
        do: Map.delete(slot, :personal_session_id)
  end

  def service_slots(branch, offers, dates, now, public?, opts \\ []) do
    context =
      window(branch, offers, dates, now, Keyword.merge(opts, staff: !public?, consumer: :day))

    context = Map.put(context, :staff, !public?)
    today = Calendar.local_date(now, branch)

    fixed =
      if opts[:ignored], do: [], else: PersonalSlots.open(branch, offers, dates, now, public?)

    slots =
      if opts[:first_available] do
        personal = Enum.group_by(fixed, &Calendar.local_date(&1.starts_at, branch))

        Enum.find_value(dates, [], fn day ->
          case calculate(context, branch, offers, [day], today, Map.get(personal, day, [])) do
            [] -> nil
            slots -> slots
          end
        end)
      else
        calculate(context, branch, offers, dates, today, fixed)
      end
      |> Enum.map(&Map.delete(&1, :personal_session_id))

    if day = opts[:day_state] do
      closed =
        slots == [] and
          Enum.all?(offers, fn offer ->
            match?(%{working: []}, context.working[{offer.performer_id, day}])
          end)

      {slots, closed}
    else
      slots
    end
  end

  def explain(branch, offer, start, public?) do
    now = DateTime.utc_now()
    person = offer.performer_id
    day = Calendar.local_date(start, branch)
    dates = Date.range(day, day)
    lock_readers(branch, [offer])

    context =
      window(branch, [offer], dates, now, staff: !public?, explain: true)
      |> Map.put(:staff, !public?)

    fixed = PersonalSlots.open(branch, [offer], dates, now, public?)

    cond do
      Enum.any?(fixed, &(stamp(&1.starts_at) == stamp(start))) ->
        :available

      not Calendar.in_booking_window?(start, branch, now) ->
        :outside_horizon

      Enum.any?(
        starts(context, branch, person, day, start),
        &fits_offer?(context, branch, person, &1, offer)
      ) ->
        :available

      true ->
        unavailable_reason(context, branch, offer, start)
    end
  end

  defp unavailable_reason(context, branch, offer, start) do
    person = offer.performer_id

    span =
      Calendar.occupied_span(start, DateTime.add(start, offer.duration_minutes, :minute), offer)

    {left, right} = span

    from = stamp(left)
    to = stamp(right)
    working = context.working[{person, Calendar.local_date(left, branch)}].working

    finish =
      Enum.find_value(context.intervals[person], fn {a, b} -> if a <= from and from < b, do: b end)

    rules = Map.get(context.rules, person, [])

    cond do
      not Enum.any?(working, fn {a, b} -> a <= from and from < b end) -> :closed
      is_nil(finish) -> :busy
      finish < to -> {:short, div(to - finish + 59_999_999, 60_000_000)}
      not Window.permits?(branch, rules, offer.service_id, start, span) -> :restricted
      true -> :outside_online
    end
  end

  defp calculate(context, branch, offers, dates, today, fixed) do
    calculated =
      for date <- dates,
          Date.diff(date, today) in 0..branch.booking_horizon_days,
          offer <- offers,
          starts <- starts(context, branch, offer.performer_id, date, nil),
          fits_offer?(context, branch, offer.performer_id, starts, offer),
          do:
            Map.merge(offer, %{
              starts_at: starts,
              ends_at: DateTime.add(starts, offer.duration_minutes, :minute)
            })

    (fixed ++ calculated)
    |> Enum.uniq_by(
      &{&1.performer_id, &1.service_id, DateTime.to_unix(&1.starts_at, :microsecond)}
    )
  end

  defp lock_readers(branch, offers) do
    if branch.schedule_mode,
      do:
        Scope.lock_performers(branch.organization_id, Enum.map(offers, & &1.performer_id), :read)
  end

  defp window(branch, offers, days, now, opts) do
    performers = Enum.uniq(Enum.map(offers, & &1.performer_id))
    {start, _} = Calendar.bounds(days.first, branch)
    {_, stop} = Calendar.bounds(days.last, branch)
    before = Enum.max([0 | Enum.map(offers, & &1.buffer_before_minutes)])

    after_start =
      Enum.max([0 | Enum.map(offers, &(&1.duration_minutes + &1.buffer_after_minutes))])

    first = Calendar.local_date(DateTime.add(start, -before, :minute), branch)
    last = Calendar.local_date(DateTime.add(stop, after_start * 60 - 1, :second), branch)
    range = Date.range(first, last)
    {left, _} = Calendar.bounds(first, branch)
    {_, right} = Calendar.bounds(last, branch)

    {windows, manual, working} =
      if branch.schedule_mode || opts[:ignored] || opts[:explain] do
        {schedule, rules} =
          if opts[:ignored] || opts[:explain],
            do: Calendar.period_windows(branch, performers, range, opts[:ignored] || 0),
            else:
              Ritmica.Scheduling.AvailabilityRead.period(
                branch,
                performers,
                range,
                opts[:consumer] || :period
              )

        {Map.new(schedule, fn {key, row} -> {key, row.free} end), rules, schedule}
      else
        {Projection.read_window(branch, performers, range, opts),
         Window.overlapping(branch, performers, {left, right}), %{}}
      end

    hours =
      if branch.schedule_mode || opts[:staff],
        do: %{},
        else: OnlineHours.window(branch, performers, days)

    intervals =
      Map.new(performers, fn id ->
        merged =
          Date.range(first, last)
          |> Enum.flat_map(&Map.get(windows, {id, &1}, []))
          |> Enum.reduce([], fn
            {from, to}, [{a, from} | tail] -> [{a, to} | tail]
            interval, acc -> [interval | acc]
          end)

        {id, merged}
      end)

    %{
      rules: Enum.group_by(manual, & &1.performer_id),
      working: working,
      windows: windows,
      hours: hours,
      intervals: intervals,
      boundaries: {stamp(left), stamp(right)},
      # On a regular local day the UTC offset is constant. Keep the timezone database
      # path for short and long days so gaps and repeated wall times stay distinct.
      regular_days:
        Map.new(days, fn day ->
          {first, last} = Calendar.bounds(day, branch)
          {day, if(DateTime.diff(last, first, :second) == 86400, do: DateTime.to_unix(first))}
        end),
      now: now,
      earliest: stamp(DateTime.add(now, branch.booking_notice_minutes, :minute))
    }
  end

  defp starts(context, branch, person, day, exact) do
    if context.windows[{person, day}] in [nil, []] do
      []
    else
      grid = Map.get(context.hours, {person, day}, 0..1439//branch.booking_step_minutes)

      midnight = context.regular_days[day]

      candidates =
        Stream.flat_map(grid, fn minute ->
          if midnight,
            do: [DateTime.from_unix!(midnight + minute * 60) |> Calendar.utc()],
            else: Calendar.local_times(day, Time.add(~T[00:00:00], minute, :minute), branch)
        end)

      extra =
        if branch.schedule_mode != nil or context[:staff],
          do: Window.exact_starts(Map.get(context.rules, person, []), branch, day),
          else: []

      candidates =
        if extra == [],
          do: candidates,
          else: Enum.concat(candidates, extra) |> Enum.uniq_by(&stamp/1) |> Enum.sort(DateTime)

      candidates
      |> Stream.filter(
        &(stamp(&1) >= context.earliest and (is_nil(exact) or DateTime.compare(exact, &1) == :eq))
      )
    end
  end

  defp count(context, branch, person, start, durations) do
    Enum.reduce(durations, 0, fn {offer, quantity}, acc ->
      if fits_offer?(context, branch, person, start, offer), do: acc + quantity, else: acc
    end)
  end

  defp fits_offer?(context, branch, person, start, offer) do
    {left, right} = context.boundaries
    from = stamp(start) - offer.buffer_before_minutes * 60_000_000
    to = stamp(start) + (offer.duration_minutes + offer.buffer_after_minutes) * 60_000_000
    rules = Map.get(context.rules, person, [])

    if rules == [] and from >= left and to <= right do
      Enum.any?(context.intervals[person], fn {a, b} -> a <= from and b >= to end)
    else
      ends = DateTime.add(start, offer.duration_minutes, :minute)
      span = Calendar.occupied_span(start, ends, offer)

      (is_nil(branch.schedule_mode) or Calendar.allowed_start?(start, branch, context.now) or
         Window.exact_start?(rules, offer.service_id, start)) and
        Window.permits?(branch, rules, offer.service_id, start, span) and
        Enum.any?(context.intervals[person], fn {a, b} -> a <= from and b >= to end)
    end
  end

  defp stamp(datetime), do: DateTime.to_unix(datetime, :microsecond)
end
