defmodule Ritmica.Scheduling.WorkScheduleFacts do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Repo}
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

        booked = bookings(org, branch_id, occupied)
        sessions = sessions(org, branch_id, occupied)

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

  def summarize(entries, working, closures) do
    booked = entries |> Enum.filter(&(&1.kind == :booked)) |> Enum.sort_by(& &1.interval)
    open_sessions = Enum.filter(entries, &(&1.kind == :open_session))
    busy = Enum.map(booked, & &1.interval)
    open = Enum.map(open_sessions, & &1.interval)
    reserved = for %{kind: :reserved, interval: interval} <- entries, do: interval
    unavailable = for %{kind: :unavailable, interval: interval} <- entries, do: interval
    occupied = merge(busy ++ open ++ reserved ++ unavailable ++ closures)
    free = subtract(working, occupied)

    %{
      booked: booked,
      occupied_minutes: minutes(merge(busy)),
      free: free,
      free_minutes: minutes(merge(free ++ open)),
      open_sessions: open_sessions,
      outside: Enum.any?(busy ++ open, &(subtract([&1], working) != [])),
      reserved: merge(reserved),
      blocks: merge(unavailable ++ closures)
    }
  end

  defp bookings(org, branch, occupancies) do
    ids = Enum.map(occupancies, & &1.id)

    Repo.all(
      from(b in Booking,
        where:
          b.organization_id == ^org and b.branch_id == ^branch and b.occupancy_id in ^ids and
            b.status != :cancelled and not b.payment_hold,
        select: {b.occupancy_id, {b.starts_at, b.ends_at}}
      )
    )
    |> Map.new()
  end

  defp sessions(org, branch, occupancies) do
    ids = Enum.map(occupancies, & &1.id)

    Repo.all(
      from(s in Session,
        as: :session,
        join: series in Series,
        on: series.organization_id == s.organization_id and series.id == s.series_id,
        left_join: b in Booking,
        on:
          b.organization_id == s.organization_id and b.session_id == s.id and
            b.status != :cancelled,
        where:
          s.organization_id == ^org and s.branch_id == ^branch and s.occupancy_id in ^ids and
            is_nil(s.cancelled_at),
        group_by: [s.id, series.kind],
        select: {
          s,
          series.kind,
          count(b.id),
          filter(count(b.id), not b.payment_hold),
          exists(
            from(i in Ritmica.Payments.ShiftItem, where: i.session_id == parent_as(:session).id)
          )
        }
      )
    )
    |> Map.new(fn {session, kind, bookings, actual_bookings, pending_cancellation?} ->
      state =
        cond do
          kind == :group or actual_bookings > 0 ->
            :booked

          bookings == 0 and is_nil(session.attendance_closed_at) and not pending_cancellation? ->
            :open_session

          true ->
            :reserved
        end

      {session.occupancy_id, {state, session.starts_at, session.ends_at, session.id}}
    end)
  end

  defp activity(o, branch, booked, sessions) do
    busy = {us(o.starts_at), us(o.ends_at)}

    booking =
      case booked[o.id] do
        {start, finish} -> {:booked, start, finish, nil}
        nil -> nil
      end

    case {o.branch_id == branch, booking || sessions[o.id]} do
      {true, {kind, start, finish, session}} when kind in [:booked, :open_session] ->
        interval = {us(start), us(finish)}
        entry = %{id: o.id, kind: kind, interval: interval, session: session, starts_at: start}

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
