defmodule Ritmica.Scheduling.BookingWeek do
  @moduledoc false

  alias Ritmica.Scheduling.{Calendar, Offers, OnlineHours, Projection, Scope, Window}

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
      branch = Ritmica.Catalog.Service.apply_policy(branch, service)
      today = Calendar.local_date(now, branch)
      last = Date.add(today, branch.booking_horizon_days)
      first = week || today
      day = day || first

      if Date.diff(first, today) in 0..branch.booking_horizon_days and
           Date.diff(day, first) in 0..6 and Date.compare(day, last) != :gt do
        offers =
          Offers.for_service(branch, service, performer, scope)
          |> Enum.reject(&(&1.service_type == "group"))

        offers =
          if allowed,
            do: Enum.filter(offers, &MapSet.member?(allowed, {&1.service_id, &1.performer_id})),
            else: offers

        through = Date.add(first, min(Date.diff(last, first), 6))
        days = if starts_at, do: Date.range(day, day), else: Date.range(first, through)
        context = window(branch, offers, days, now)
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

          {:ok, Enum.sort_by(options, &{&1.performer_id, &1.service_id})}
        else
          {:ok,
           index(branch, context, people, Date.range(first, Date.add(first, 6)), day, today, last)}
        end
      else
        {:error, :invalid_selection}
      end
    end
  end

  defp index(branch, context, people, days, day, today, last) do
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
      # Fetch in weeks so branches with near-term availability need only one window.
      days = Date.range(today, Date.add(today, min(6, branch.booking_horizon_days)))

      offers =
        Enum.filter(
          Offers.for_service(branch, nil, :any, :public),
          &(&1.service_type != "group" and
              MapSet.member?(offered, {&1.service_id, &1.performer_id}))
        )

      context = window(branch, offers, days, now)

      times =
        offers
        |> Enum.group_by(& &1.performer_id)
        |> Map.new(fn {person, own_offers} ->
          starts =
            days
            |> Stream.flat_map(&starts(context, branch, person, &1, nil))
            |> Stream.filter(fn start ->
              Enum.any?(own_offers, &fits_offer?(context, branch, person, start, &1))
            end)
            |> Enum.take(3)

          {person, starts}
        end)

      {:ok, times}
    end
  end

  def journal_slots(branch, offers, dates, public?) do
    now = DateTime.utc_now()
    context = window(branch, offers, dates, now)
    context = Map.put(context, :staff, !public?)
    context = if public?, do: context, else: %{context | hours: %{}}
    today = Calendar.local_date(now, branch)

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
  end

  defp window(branch, offers, days, now) do
    performers = Enum.uniq(Enum.map(offers, & &1.performer_id))
    first = Date.add(days.first, -1)
    last = Date.add(days.last, 1)
    # Use a halo for buffers and visits crossing local midnight.
    windows = Projection.read_window(branch, performers, Date.range(first, last))
    hours = OnlineHours.window(branch, performers, days)
    {left, _} = Calendar.bounds(first, branch)
    {_, right} = Calendar.bounds(last, branch)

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
      rules:
        Window.overlapping(
          branch,
          performers,
          {DateTime.add(
             left,
             -Enum.max([0 | Enum.map(offers, & &1.buffer_before_minutes)]),
             :minute
           ),
           DateTime.add(
             right,
             Enum.max([0 | Enum.map(offers, &(&1.duration_minutes + &1.buffer_after_minutes))]),
             :minute
           )}
        )
        |> Enum.group_by(& &1.performer_id),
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
        if context[:staff],
          do: Window.exact_starts(Map.get(context.rules, person, []), branch, day),
          else: []

      candidates =
        if extra == [],
          do: candidates,
          else: Stream.concat(candidates, extra) |> Stream.uniq_by(&stamp/1)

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

      Window.permits?(rules, offer.service_id, start, span) and
        fits?(branch, span, person, context.intervals, context.windows, context.boundaries)
    end
  end

  defp fits?(branch, {starts, ends} = span, performer, intervals, windows, {left, right}) do
    from = stamp(starts)
    to = stamp(ends)
    clipped? = from < left or to > right

    Enum.any?(intervals[performer], fn {a, b} ->
      a <= max(left, from) and b >= min(right, to)
    end) and
      (not clipped? or
         Calendar.fits?(branch, span, fn day ->
           Map.get_lazy(windows, {performer, day}, fn -> Calendar.free(branch, performer, day) end)
         end))
  end

  defp stamp(datetime), do: DateTime.to_unix(datetime, :microsecond)
end
