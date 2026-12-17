defmodule Ritmica.Scheduling.Windows.WindowConflicts do
  @moduledoc false
  alias Ritmica.Repo
  alias Ritmica.Spaces.Availability
  alias Ritmica.Scheduling.Calendar
  alias Ritmica.Scheduling.Occupancy
  alias Ritmica.Scheduling.Offers
  alias Ritmica.Scheduling.Rule
  alias Ritmica.Scheduling.Scope
  alias Ritmica.Scheduling.Session
  alias Ritmica.Scheduling.Window
  import Ecto.Query

  def inspect_items(branch, rows, opts \\ []) do
    ids = Enum.uniq(Enum.map(rows, & &1.performer_id))
    left = rows |> Enum.map(& &1.starts_at) |> Enum.min(DateTime)
    right = rows |> Enum.map(& &1.ends_at) |> Enum.max(DateTime)
    old = Window.overlapping(branch, ids, {left, right})
    source_ids = Enum.flat_map(rows, &List.wrap(&1[:source_id]))

    sources =
      Repo.all(
        from(w in Window,
          where:
            w.organization_id == ^branch.organization_id and w.branch_id == ^branch.id and
              w.id in ^source_ids and w.performer_id in ^ids
        )
      )
      |> Map.new(&{&1.id, &1})

    {occupied_left, occupied_right} =
      Enum.reduce(Map.values(sources), {left, right}, fn source, {l, r} ->
        {Enum.min([l, source.starts_at], DateTime), Enum.max([r, source.ends_at], DateTime)}
      end)

    occupied =
      Repo.all(
        from(o in Occupancy,
          where:
            o.organization_id == ^branch.organization_id and o.performer_id in ^ids and o.active and
              o.starts_at < ^occupied_right and o.ends_at > ^occupied_left
        )
      )

    rules = Repo.all(from(r in Rule, where: r.branch_id == ^branch.id and r.performer_id in ^ids))
    offers = Offers.for_service(branch, nil, :any, :system)
    series_conflicts = series_conflicts(branch, rows)

    public_pairs =
      if Enum.any?(rows, &(&1.kind == :exact)) and
           Scope.allow_public(branch.organization_id) == :ok do
        MapSet.new(
          Offers.for_service(branch, nil, :any, :public),
          &{&1.performer_id, &1.service_id}
        )
      else
        MapSet.new()
      end

    capacities =
      rows
      |> Enum.flat_map(fn row -> if row.kind == :group, do: row.service_ids, else: [] end)
      |> Enum.uniq()
      |> group_capacities(branch.organization_id)

    Enum.map(rows, fn row ->
      own = Enum.filter(rules, &(&1.performer_id == row.performer_id))

      days =
        Date.range(
          Calendar.local_date(row.starts_at, branch),
          Calendar.local_date(DateTime.add(row.ends_at, -1, :microsecond), branch)
        )

      collision = fn other ->
        other.performer_id == row.performer_id and DateTime.before?(other.starts_at, row.ends_at) and
          DateTime.after?(other.ends_at, row.starts_at)
      end

      source = sources[row[:source_id]]
      existing = Enum.filter(old, &(collision.(&1) and &1.id != row[:source_id]))
      span = {row.starts_at, row.ends_at}

      same =
        Enum.find(existing, fn w ->
          w.kind == row.kind && w.service_ids == row.service_ids &&
            DateTime.compare(w.starts_at, row.starts_at) == :eq &&
            DateTime.compare(w.ends_at, row.ends_at) == :eq &&
            same_start?(w.session_start, row[:session_start])
        end)

      available =
        Enum.filter(
          offers,
          &(&1.performer_id == row.performer_id and
              &1.service_type == "group" == (row.kind == :group))
        )

      no_change =
        is_nil(source) and row.kind == :open and is_nil(row.service_ids) and
          Calendar.fits?(
            branch,
            span,
            &Calendar.working(
              branch,
              &1,
              own,
              old |> Enum.filter(fn w -> w.performer_id == row.performer_id end)
            )
          )

      compatible = fn other ->
        branch.schedule_mode == :master and row.kind == :open and other.kind == :open and
          row[:replace] != true
      end

      conflict =
        cond do
          row[:source_id] &&
              (is_nil(source) or source.revision != row[:source_revision] or
                 source.performer_id != row.performer_id or row.kind == :group or
                 not DateTime.after?(source.starts_at, DateTime.utc_now())) ->
            :stale

          source && Enum.count(rows, &(&1[:source_id] == source.id)) > 1 ->
            :overlap

          not DateTime.after?(row.ends_at, DateTime.utc_now()) ->
            :stale

          source &&
              Enum.any?(
                occupied,
                &(&1.performer_id == source.performer_id and
                    DateTime.before?(&1.starts_at, source.ends_at) and
                      DateTime.after?(&1.ends_at, source.starts_at))
              ) ->
            :occupied

          Enum.any?(occupied, collision) ->
            :occupied

          Enum.any?(rows, &(&1 != row and collision.(&1) and not compatible.(&1))) ->
            :overlap

          Enum.any?(existing, &(not compatible.(&1))) and is_nil(same) and
              (row[:replace] != true or row.kind == :group or
                 Enum.any?(existing, fn w ->
                   w.id in source_ids or
                       (w.kind == :exact and
                          (DateTime.after?(row.starts_at, w.starts_at) or
                             DateTime.before?(row.ends_at, w.ends_at)))
                 end)) ->
            :overlap

          row.kind == :group and is_integer(row[:group_series]) and
              MapSet.member?(
                series_conflicts,
                series_start_key(row.group_series, row.session_start)
              ) ->
            :series_start

          not Enum.all?(row.service_ids || [], fn id ->
            Enum.any?(available, &(&1.service_id == id))
          end) ->
            :offer

          row.kind in [:exact, :group] and not exact_bounds?(row, available) ->
            :offer

          row.kind == :group and row[:open_group_time] != true and
              not Calendar.fits?(
                branch,
                span,
                &Calendar.working(
                  branch,
                  &1,
                  own,
                  Enum.filter(old, fn w -> w.performer_id == row.performer_id end)
                )
              ) ->
            :outside_shift

          row.kind != :closed and row[:override_day_off] != true and
              Enum.any?(days, &(not Calendar.workday_available?(own, &1))) ->
            :day_off

          row.kind != :closed and
              not Calendar.fits?(branch, span, &Calendar.working(branch, &1, own, [row])) ->
            :break

          true ->
            nil
        end

      affected_ids = occupied |> Enum.filter(collision) |> Enum.map(& &1.id)

      affected_bookings =
        if affected_ids == [] do
          []
        else
          Repo.all(
            from(b in Ritmica.Scheduling.Booking,
              left_join: s in Ritmica.Scheduling.Session,
              on: s.id == b.session_id,
              where:
                b.branch_id == ^branch.id and b.status == :confirmed and
                  (b.occupancy_id in ^affected_ids or s.occupancy_id in ^affected_ids),
              order_by: b.id,
              select: b.id
            )
          )
        end

      cabinet_only =
        row.kind == :exact and
          (not MapSet.member?(public_pairs, {row.performer_id, hd(row.service_ids)}) or
             not Window.allowed_start?(
               branch,
               row.performer_id,
               hd(row.service_ids),
               row.session_start,
               DateTime.utc_now(),
               [row],
               false
             ))

      %{
        item: row,
        reservation: group_reservation(branch, row, conflict, available, capacities),
        group_space: nil,
        affected_bookings: affected_bookings,
        source: source,
        conflict: conflict,
        existing: same && same.id,
        unchanged: no_change and existing == [],
        replace: if(is_nil(same) and row[:replace] == true, do: existing, else: []),
        minimum_minutes:
          if(row.kind == :open && row.service_ids != nil,
            do:
              available
              |> Enum.filter(&(&1.service_id in row.service_ids))
              |> Enum.map(
                &(&1.duration_minutes + &1.buffer_before_minutes + &1.buffer_after_minutes)
              )
              |> Enum.min(fn -> nil end)
          ),
        cabinet_only: cabinet_only
      }
    end)
    |> inspect_spaces(branch.organization_id, opts)
  end

  defp series_conflicts(branch, rows) do
    requested = Enum.filter(rows, &(&1.kind == :group and is_integer(&1[:group_series])))

    if requested == [] do
      MapSet.new()
    else
      series_ids = Enum.map(requested, & &1.group_series) |> Enum.uniq()
      starts = Enum.map(requested, &Calendar.utc(&1.session_start)) |> Enum.uniq()

      existing =
        Repo.all(
          from(s in Session,
            where:
              s.organization_id == ^branch.organization_id and s.branch_id == ^branch.id and
                s.series_id in ^series_ids and s.starts_at in ^starts,
            select: {s.series_id, s.starts_at}
          )
        )

      repeated =
        requested
        |> Enum.frequencies_by(&series_start_key(&1.group_series, &1.session_start))
        |> Enum.filter(fn {_, count} -> count > 1 end)
        |> Enum.map(&elem(&1, 0))

      MapSet.union(
        MapSet.new(existing, fn {series, start} -> series_start_key(series, start) end),
        MapSet.new(repeated)
      )
    end
  end

  defp series_start_key(series, start), do: {series, DateTime.to_unix(start, :microsecond)}

  defp group_capacities([], _org), do: %{}

  defp group_capacities(ids, org) do
    Repo.all(
      from(s in Ritmica.Catalog.Service,
        where: s.organization_id == ^org and s.id in ^ids,
        select: {s.id, s.capacity}
      )
    )
    |> Map.new()
  end

  defp group_reservation(branch, %{kind: :group} = row, nil, offers, capacities) do
    service_id = hd(row.service_ids)
    offer = Enum.find(offers, &(&1.service_id == service_id))

    %{
      branch_id: branch.id,
      performer_id: row.performer_id,
      service_id: service_id,
      starts_at: row.session_start,
      ends_at:
        row[:session_end] || DateTime.add(row.session_start, offer.duration_minutes, :minute),
      space_id: row[:space_id],
      capacity: row[:capacity] || Map.fetch!(capacities, service_id),
      buffer_before_minutes: offer.buffer_before_minutes,
      buffer_after_minutes: offer.buffer_after_minutes
    }
  end

  defp group_reservation(_, _, _, _, _), do: nil

  defp inspect_spaces(checked, org, opts) do
    rows = Enum.flat_map(checked, &List.wrap(&1.reservation))
    assigned = Availability.report(org, rows, opts)

    {reviewed, []} =
      Enum.map_reduce(checked, assigned, fn
        %{reservation: nil} = row, rest ->
          {row, rest}

        row, [%{error: nil, space_id: id} | rest] ->
          {%{row | group_space: id}, rest}

        row, [%{error: error} | rest] ->
          {%{row | conflict: {:space, error}}, rest}
      end)

    reviewed
  end

  defp same_start?(nil, nil), do: true

  defp same_start?(%DateTime{} = left, %DateTime{} = right),
    do: DateTime.compare(left, right) == :eq

  defp same_start?(_, _), do: false

  defp exact_bounds?(row, available) do
    case Enum.find(available, &(&1.service_id in row.service_ids)) do
      nil ->
        false

      offer ->
        {left, right} =
          Calendar.occupied_span(
            row.session_start,
            (row.kind == :group && row[:session_end]) ||
              DateTime.add(row.session_start, offer.duration_minutes, :minute),
            offer
          )

        DateTime.compare(left, row.starts_at) == :eq and
          DateTime.compare(right, row.ends_at) == :eq
    end
  end
end
