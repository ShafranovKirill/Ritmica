defmodule RitmicaWeb.GroupsLive.ScheduleEditor.Recurrence do
  @moduledoc false
  alias Ritmica.Organizations.BranchTime, as: Calendar
  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.GroupsLive.Workspace, only: [trainers: 2]

  @max_occurrences 104
  def occurrences(a, catalog, service) do
    with :ok <- validate_space(a),
         {:ok, dates} <- dates(a),
         true <- length(dates) in 1..@max_occurrences,
         {:ok, mode} <- series_booking_mode(a),
         {:ok, rule} <- validate_row(a, catalog, service) do
      expand(dates, rule, a, mode)
    else
      false -> {:error, :range}
      error -> error
    end
  end

  defp validate_space(%{spaces: [_ | _], row: %{"space_id" => ""}}),
    do: {:error, {:space, "Нет подходящих пространств для этой услуги"}}

  defp validate_space(_), do: :ok

  def preview_count(a) do
    case dates(a) do
      {:ok, days} -> length(days)
      _ -> 0
    end
  end

  defp dates(a) do
    with {:ok, first} <- Date.from_iso8601(a.draft["first"]),
         {:ok, last} <- Date.from_iso8601(a.draft["last"]),
         true <- Date.diff(last, first) in 0..365 do
      range = Date.range(first, last)
      missing = a.selected_days -- Enum.uniq(Enum.map(range, &Date.day_of_week/1))

      cond do
        a.selected_days == [] -> {:error, :no_days}
        missing != [] -> {:error, {:weekdays, missing}}
        true -> {:ok, Enum.filter(range, &occurs?(&1, a)) -- a.exclusions}
      end
    else
      _ -> {:error, :range}
    end
  end

  defp occurs?(day, a) do
    weekday = Date.day_of_week(day)
    {first, last} = a.original_period
    date = Date.to_iso8601(day)
    # Keep holes in existing weeks when extending a series.
    weekday in a.selected_days and
      (a.action not in ["edit", "copy"] or MapSet.member?(a.original_dates, day) or
         (!MapSet.member?(a.kept_days, day) and
            (weekday not in a.original_weekdays or date < first or date > last)))
  end

  defp validate_row(a, catalog, service) do
    row = a.row
    performer = id(row["trainer"])
    capacity = if a.kind == :personal, do: 1, else: id(row["capacity"])

    with {:ok, start} <- parse_time(row["start"]),
         {:ok, finish} <- parse_time(row["end"]),
         true <- Time.compare(start, finish) == :lt,
         true <- Enum.any?(trainers(catalog, service), &(&1.id == performer)) do
      if capacity in 1..2_147_483_647 and capacity >= customer_count(a) do
        {:ok,
         %{
           performer_id: performer,
           start: start,
           end: finish,
           capacity: capacity,
           space_id: id(row["space_id"]),
           public_booking_mode: row["public_booking_mode"]
         }}
      else
        {:error, :capacity}
      end
    else
      _ -> {:error, :rows}
    end
  end

  defp expand(dates, rule, a, mode) do
    now = DateTime.utc_now()

    Enum.reduce_while(Enum.reverse(dates), {:ok, []}, fn day, {:ok, sessions} ->
      with [start] <- Calendar.local_times(day, rule.start, a.branch),
           [finish] <- Calendar.local_times(day, rule.end, a.branch),
           true <- DateTime.after?(start, now) do
        spec = %{
          performer_id: rule.performer_id,
          capacity: rule.capacity,
          space_id: rule.space_id,
          public_booking_mode: mode || rule.public_booking_mode || :online,
          starts_at: start,
          ends_at: finish,
          open_group_time: a.draft["allow_extension"] == "true"
        }

        {:cont, {:ok, [spec | sessions]}}
      else
        false -> {:halt, {:error, {:past, day}}}
        _ -> {:halt, {:error, {:ambiguous_or_missing_local_time, [day]}}}
      end
    end)
  end

  def parse_time(<<_::binary-size(5)>> = time), do: Time.from_iso8601(time <> ":00")
  def parse_time(_), do: {:error, :invalid_time}

  def limit, do: @max_occurrences

  def customer_count(a),
    do: length(a.customers) + length(a.new_customers) + if(a.new_customer, do: 1, else: 0)

  def choose_series_booking_mode?(a),
    do: a.kind == :personal and a.action not in ["edit", "copy"] and customer_count(a) == 0

  defp series_booking_mode(a) do
    if choose_series_booking_mode?(a) do
      case a.draft["public_booking_mode"] do
        "online" -> {:ok, :online}
        "phone" -> {:ok, :phone}
        "hidden" -> {:ok, :hidden}
        _ -> {:error, :invalid_booking_mode}
      end
    else
      {:ok, nil}
    end
  end
end
