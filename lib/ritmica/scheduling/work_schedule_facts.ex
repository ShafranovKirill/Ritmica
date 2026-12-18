defmodule Ritmica.Scheduling.WorkScheduleFacts do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  alias Ritmica.Scheduling.Directory.Service
  alias Ritmica.Scheduling.Directory.Space
  alias Ritmica.Scheduling.{Booking, Calendar, Occupancy, Scope, Series, Session}

  def list(actor, org, branch_id, ids, %Date.Range{first: first, last: last} = days) do
    Access.run(actor, org, :schedule, fn member ->
      with {:ok, branch} <- Access.branch(member, branch_id) do
        people =
          from(p in Scope.performers(member),
            join: assignment in "performer_branches",
            on:
              assignment.organization_id == p.organization_id and assignment.performer_id == p.id,
            where:
              p.id in ^ids and assignment.branch_id == ^branch_id and assignment.active and
                not p.archived and is_nil(p.dismissed_at),
            select: p.id
          )

        {from, _} = Calendar.bounds(first, branch)
        {_, to} = Calendar.bounds(last, branch)

        occupied =
          Repo.all(
            from(o in Occupancy,
              where:
                o.organization_id == ^org and o.performer_id in subquery(people) and o.active and
                  o.starts_at < ^to and o.ends_at > ^from
            )
          )

        local_ids = for o <- occupied, o.branch_id == branch_id, do: o.id
        booked = bookings(org, branch_id, local_ids)
        sessions = sessions(org, branch_id, local_ids)

        activities =
          occupied
          |> Enum.group_by(& &1.performer_id, &activity(&1, branch_id, booked, sessions))

        {:ok,
         for {person, entries} <- activities, day <- days, into: %{} do
           {left, right} = Calendar.bounds(day, branch)
           bounds = {us(left), us(right)}
           {{person, day}, Enum.flat_map(entries, &clip_entry(&1, bounds))}
         end}
      end
    end)
  end

  def summarize(entries, working, closures, manual_intervals \\ []) do
    booked = entries |> Enum.filter(&(&1.kind == :booked)) |> Enum.sort_by(& &1.interval)
    busy = Enum.map(booked, & &1.interval)
    reserved = for %{kind: :reserved, interval: interval} <- entries, do: interval
    unavailable = for %{kind: :unavailable, interval: interval} <- entries, do: interval
    occupied = merge(busy ++ reserved ++ unavailable ++ closures)
    between = between_activities(booked, manual_intervals)
    free = subtract(merge(working ++ between), occupied)

    %{
      booked: booked,
      occupied_minutes: minutes(merge(busy)),
      free: free,
      free_minutes: minutes(free),
      outside: Enum.any?(busy, &(subtract([&1], working) != [])),
      reserved: merge(reserved),
      blocks: merge(unavailable ++ closures)
    }
  end

  defp between_activities([first, _ | _] = booked, manual) do
    {left, _} = first.interval
    right = booked |> Enum.map(&elem(&1.interval, 1)) |> Enum.max()

    for {from, to} <- manual, a = max(from, left), b = min(to, right), a < b, do: {a, b}
  end

  defp between_activities(_, _), do: []

  defp bookings(org, branch, ids) do
    Repo.all(
      from(b in Booking,
        join: service in Service,
        on: service.organization_id == b.organization_id and service.id == b.service_id,
        left_join: space in Space,
        on:
          space.organization_id == b.organization_id and space.branch_id == b.branch_id and
            space.id == b.space_id,
        where:
          b.organization_id == ^org and b.branch_id == ^branch and b.occupancy_id in ^ids and
            b.status != :cancelled and not b.payment_hold,
        select:
          {b.occupancy_id,
           %{
             kind: :booked,
             id: b.id,
             source: :visit,
             service: coalesce(fragment("? ->> 'service_name'", b.terms), service.name),
             starts_at: b.starts_at,
             ends_at: b.ends_at,
             seats: b.seats,
             remaining: 0,
             space_id: b.space_id,
             space: %{name: space.name, color: space.color},
             replaceable?: b.status == :confirmed and is_nil(b.session_id)
           }}
      )
    )
    |> Map.new()
  end

  defp sessions(org, branch, ids) do
    Repo.all(
      from(s in Session,
        as: :session,
        join: series in Series,
        on: series.organization_id == s.organization_id and series.id == s.series_id,
        join: service in Service,
        on: service.organization_id == s.organization_id and service.id == s.service_id,
        left_join: space in Space,
        on:
          space.organization_id == s.organization_id and space.branch_id == s.branch_id and
            space.id == s.space_id,
        left_join: b in Booking,
        on:
          b.organization_id == s.organization_id and b.session_id == s.id and
            b.status != :cancelled,
        where:
          s.organization_id == ^org and s.branch_id == ^branch and s.occupancy_id in ^ids and
            is_nil(s.cancelled_at),
        group_by: [s.id, series.kind, service.name, space.name, space.color],
        select: {
          s,
          series.kind,
          service.name,
          %{name: space.name, color: space.color},
          count(b.id),
          filter(count(b.id), not b.payment_hold),
          coalesce(filter(sum(b.seats), b.status in [:confirmed, :completed]), 0),
          exists(
            from(i in Ritmica.Payments.ShiftItem, where: i.session_id == parent_as(:session).id)
          )
        }
      )
    )
    |> Map.new(fn {session, kind, name, space, bookings, actual_bookings, seats,
                   pending_cancellation?} ->
      state =
        cond do
          actual_bookings > 0 -> :booked
          pending_cancellation? -> :reserved
          kind == :group or bookings == 0 -> :booked
          true -> :reserved
        end

      {session.occupancy_id,
       %{
         id: session.id,
         source: kind,
         kind: state,
         service: name,
         starts_at: session.starts_at,
         ends_at: session.ends_at,
         seats: seats,
         remaining: max(session.capacity - seats, 0),
         space_id: session.space_id,
         space: space,
         series: session.series_id,
         replaceable?:
           kind == :group and not pending_cancellation? and is_nil(session.attendance_closed_at)
       }}
    end)
  end

  defp activity(o, branch, booked, sessions) do
    busy = {us(o.starts_at), us(o.ends_at)}

    case {o.branch_id == branch, sessions[o.id] || booked[o.id]} do
      {true, %{kind: :booked, starts_at: start, ends_at: finish} = details} ->
        interval = {us(start), us(finish)}
        entry = %{id: o.id, kind: :booked, interval: interval, details: details}

        buffers =
          for pad <- subtract([busy], [interval]), do: %{id: o.id, kind: :reserved, interval: pad}

        [entry | buffers]

      {same_branch?, _} ->
        [%{id: o.id, kind: if(same_branch?, do: :reserved, else: :unavailable), interval: busy}]
    end
  end

  defp clip_entry(entries, {left, right}) do
    for %{interval: {start, finish}} = entry <- entries,
        a = max(start, left),
        b = min(finish, right),
        a < b,
        do: %{entry | interval: {a, b}}
  end

  defp subtract(intervals, cuts) do
    Enum.reduce(cuts, intervals, fn {left, right}, remaining ->
      Enum.flat_map(remaining, fn
        {from, to} when right <= from or left >= to ->
          [{from, to}]

        {from, to} ->
          Enum.filter([{from, min(left, to)}, {max(from, right), to}], fn {a, b} -> a < b end)
      end)
    end)
  end

  defp merge(intervals) do
    intervals
    |> Enum.sort()
    |> Enum.reduce([], fn
      {a, b}, [{from, to} | rest] when a <= to -> [{from, max(to, b)} | rest]
      interval, acc -> [interval | acc]
    end)
    |> Enum.reverse()
  end

  defp minutes(intervals),
    do: div(Enum.sum(for {left, right} <- intervals, do: right - left), 60_000_000)

  defp us(datetime), do: DateTime.to_unix(datetime, :microsecond)
end
