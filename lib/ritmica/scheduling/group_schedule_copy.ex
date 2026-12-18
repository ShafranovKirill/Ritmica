defmodule Ritmica.Scheduling.GroupScheduleCopy do
  @moduledoc "Copies draft group timetable rows onto weekdays of a local date range."
  alias Ritmica.Access
  alias Ritmica.Scheduling.{Calendar, Offers, Scope, Windows}

  def copy_row(row), do: copy_day([row])

  def copy_day(rows) when is_list(rows),
    do:
      Enum.map(
        rows,
        &Map.take(&1, [
          :time,
          :performer_id,
          :service_id,
          :capacity,
          :utc_offset,
          :duration,
          :source_session_id,
          :space_ids_by_date,
          :space_id
        ])
      )

  def preview(actor, org, branch, rows, range, weekdays) do
    review(actor, org, branch, rows, range, weekdays, fn _items, plan -> {:ok, plan} end)
  end

  def confirm(actor, org, branch, rows, range, weekdays, revision, key) do
    Access.run_in_block(actor, org, :edit_groups, :group_classes, fn member ->
      with {:ok, _} <- Scope.branch(member, org, branch),
           true <- Windows.can_place_groups?(member) do
        Ritmica.Command.run(
          org,
          "group_schedule_copy",
          key,
          {actor, branch, rows, range, weekdays, revision},
          fn ->
            review(actor, org, branch, rows, range, weekdays, fn items, plan ->
              if plan.revision == revision and plan.conflicts == [] do
                Windows.apply(actor, org, branch, items, plan.entries, key)
              else
                {:error, {:review, plan}}
              end
            end)
          end,
          &{:ok, &1}
        )
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp selected_dates(%Date.Range{first: first, last: last, step: 1} = range, weekdays)
       when is_list(weekdays) and weekdays != [] do
    if Date.diff(last, first) in 0..727 && Enum.all?(weekdays, &(&1 in 1..7)),
      do: {:ok, Enum.filter(range, &(Date.day_of_week(&1) in weekdays))},
      else: {:error, :invalid_selection}
  end

  defp selected_dates(dates, []) when is_list(dates) and length(dates) in 1..104 do
    if Enum.all?(dates, &is_struct(&1, Date)),
      do: {:ok, dates |> Enum.uniq() |> Enum.sort(Date)},
      else: {:error, :invalid_selection}
  end

  defp selected_dates(_, _), do: {:error, :invalid_selection}

  defp review(actor, org, id, rows, selection, weekdays, callback)
       when is_list(rows) and rows != [] do
    Access.run(actor, org, :edit_groups, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, id),
           {:ok, dates} <- selected_dates(selection, weekdays),
           true <- (length(rows) * length(dates)) in 1..104,
           {:ok, items} <- build(branch, member, rows, dates),
           {:ok, entries} <- Windows.preview(actor, org, id, items) do
        conflicts = Enum.reject(entries, &is_nil(&1.conflict))

        plan = %{
          entries: entries,
          dates: dates,
          creations: length(entries) - length(conflicts),
          conflicts: conflicts,
          affected_bookings: Enum.flat_map(entries, & &1.affected_bookings) |> Enum.uniq(),
          revision:
            Ritmica.Organizations.Directory.fingerprint({rows, dates, entries}) |> Base.encode16()
        }

        callback.(items, plan)
      else
        false -> {:error, :invalid_selection}
        error -> error
      end
    end)
  end

  defp review(_, _, _, _, _, _, _), do: {:error, :invalid_selection}

  defp build(branch, member, rows, dates) do
    offers =
      Offers.for_service(branch, nil, :any, member)
      |> Map.new(&{{&1.performer_id, &1.service_id}, &1})

    items =
      for date <- dates, row <- rows do
        with %{time: %Time{} = time, performer_id: person, service_id: service, capacity: seats}
             when seats in 1..2_147_483_647 <- row,
             %{service_type: "group"} = offer <- offers[{person, service}],
             [start] <- local_starts(date, time, branch, row[:utc_offset]) do
          duration = if row[:duration] in 60..86_400, do: row[:duration]
          finish = DateTime.add(start, duration || offer.duration_minutes * 60, :second)
          {left, right} = Calendar.occupied_span(start, finish, offer)

          %{
            kind: :group,
            performer_id: person,
            service_ids: [service],
            capacity: seats,
            session_start: start,
            session_end: if(duration, do: finish),
            copy_key: "#{row[:source_session_id]}-#{Date.to_iso8601(date)}",
            space_id:
              Map.get(row[:space_ids_by_date] || %{}, Date.to_iso8601(date), row[:space_id]),
            starts_at: left,
            ends_at: right
          }
        else
          _ -> :invalid
        end
      end

    if :invalid in items or length(Enum.uniq(items)) != length(items),
      do: {:error, :invalid_selection},
      else: {:ok, items}
  end

  defp local_starts(date, time, branch, offset) do
    case Calendar.local_times(date, time, branch) do
      [_, _] = repeated ->
        Enum.filter(repeated, fn start ->
          local = DateTime.shift_zone!(start, branch.time_zone)
          offset == local.utc_offset + local.std_offset
        end)

      starts ->
        starts
    end
  end
end
