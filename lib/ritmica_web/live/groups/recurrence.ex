defmodule RitmicaWeb.GroupsLive.ScheduleEditor.Recurrence do
  @moduledoc false
  alias Ritmica.Organizations.BranchTime, as: Calendar
  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.GroupsLive.Workspace, only: [trainers: 2]

  @max_occurrences 104
  def occurrences(a, catalog, service) do
    with {:ok, first} <- Date.from_iso8601(a.draft["first"]),
         {:ok, last} <- Date.from_iso8601(a.draft["last"]),
         {:ok, mode} <- series_booking_mode(a),
         true <- Date.diff(last, first) in 0..365,
         {:ok, rules} <- validate_rows(a.rows, catalog, service, customer_count(a), a[:kind]),
         :ok <- check_weekdays(a.rows, first, last),
         dates = Enum.reject(Date.range(first, last), &(&1 in a.exclusions)),
         pairs =
           for(day <- dates, {_, rule} = entry <- rules, occurs?(day, rule, a), do: {day, entry}),
         true <- length(pairs) in 1..@max_occurrences,
         {:ok, {sessions, breaks}} <- expand(pairs, a, mode),
         true <- sessions != [] do
      {:ok, sessions, breaks}
    else
      {:error, _} = error -> error
      _ -> {:error, :range}
    end
  end

  defp occurs?(day, %{weekday: weekday, original_dates: dates}, a) do
    if is_list(dates) && a.original_period == {a.draft["first"], a.draft["last"]},
      do: day in dates,
      else: Date.day_of_week(day) == weekday
  end

  def check_weekdays(rows, first, last) do
    weekdays = MapSet.new(Date.range(first, last), &Date.day_of_week/1)

    missing =
      rows
      |> Map.values()
      |> Enum.map(& &1["weekday"])
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(weekdays, &1))
      |> Enum.sort()

    if missing == [], do: :ok, else: {:error, {:weekdays, missing}}
  end

  def preview_count(rows, draft, exclusions, original_period) do
    with {:ok, first} <- Date.from_iso8601(draft["first"]),
         {:ok, last} <- Date.from_iso8601(draft["last"]),
         true <- Date.diff(last, first) in 0..365 do
      days = Enum.reject(Date.range(first, last), &(&1 in exclusions))
      context = %{draft: draft, original_period: original_period}

      rows
      |> Map.values()
      |> Enum.filter(&(&1["kind"] == "session"))
      |> Enum.sum_by(fn row ->
        rule = %{weekday: row["weekday"], original_dates: row["original_dates"]}
        Enum.count(days, &occurs?(&1, rule, context))
      end)
    end
  end

  defp validate_rows(rows, catalog, service, guests, kind) do
    group_trainers = MapSet.new(trainers(catalog, service), & &1.id)
    active = MapSet.new(catalog.people, & &1.id)

    rows
    |> Enum.sort_by(fn {key, _} -> id(key) end)
    |> Enum.reduce_while({:ok, []}, fn {key, row}, {:ok, acc} ->
      with {:ok, start} <- parse_time(row["start"]),
           {:ok, finish} <- parse_time(row["end"]),
           true <- Time.compare(start, finish) == :lt,
           true <- row["kind"] in ~w(session break) do
        base = %{
          row_key: key,
          weekday: row["weekday"],
          performer_id: id(row["trainer"]),
          start: start,
          end: finish,
          original_dates: row["original_dates"],
          public_booking_mode: row["public_booking_mode"]
        }

        if row["kind"] == "break" do
          if MapSet.member?(active, base.performer_id),
            do: {:cont, {:ok, [{:break, base} | acc]}},
            else: {:halt, {:error, :rows}}
        else
          case if(kind == :personal, do: 1, else: id(row["capacity"])) do
            capacity when capacity in 1..2_147_483_647 and capacity >= guests ->
              if MapSet.member?(group_trainers, base.performer_id) do
                rule = Map.merge(base, %{capacity: capacity, space_id: id(row["space_id"])})
                {:cont, {:ok, [{:session, rule} | acc]}}
              else
                {:halt, {:error, :rows}}
              end

            _ ->
              {:halt, {:error, :capacity}}
          end
        end
      else
        _ -> {:halt, {:error, :rows}}
      end
    end)
  end

  defp expand(pairs, a, mode) do
    now = DateTime.utc_now()

    Enum.reduce_while(pairs, {:ok, {[], []}}, fn {day, {type, rule}}, {:ok, {sessions, breaks}} ->
      with [start] <- Calendar.local_times(day, rule.start, a.branch),
           [finish] <- Calendar.local_times(day, rule.end, a.branch),
           true <- DateTime.after?(start, now) do
        case type do
          :break ->
            {:cont, {:ok, {sessions, [Map.put(rule, :day, day) | breaks]}}}

          :session ->
            spec = %{
              performer_id: rule.performer_id,
              capacity: rule.capacity,
              occurrence_key: "#{rule.row_key}-#{Date.to_iso8601(day)}",
              space_id:
                Map.get(
                  a.space_overrides,
                  "#{rule.row_key}-#{Date.to_iso8601(day)}",
                  rule.space_id
                ),
              public_booking_mode: mode || rule.public_booking_mode || :online,
              starts_at: start,
              ends_at: finish,
              open_group_time: a.draft["allow_extension"] == "true"
            }

            {:cont, {:ok, {[spec | sessions], breaks}}}
        end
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
