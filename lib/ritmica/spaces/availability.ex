defmodule Ritmica.Spaces.Availability do
  @moduledoc "Checks final, buffered room occupancy in the current organization transaction."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Spaces.Directory
  alias Ritmica.Organizations.Branch
  alias Ritmica.ReservationFacts.{Booking, BookingReservations, Occupancy, Session}
  alias Ritmica.Organizations.BranchTime, as: Schedule
  alias Ritmica.Spaces.Space

  def decorate([]), do: []

  def decorate([first | _] = rows) do
    org = first.organization_id
    ids = Enum.flat_map(rows, &List.wrap(Map.get(&1, :session_id)))

    inherited =
      if ids == [],
        do: %{},
        else:
          Map.new(
            Repo.all(
              from(s in Session,
                where: s.organization_id == ^org and s.id in ^ids,
                select: {s.id, s.space_id}
              )
            )
          )

    space_ids =
      Enum.map(rows, &(&1.space_id || inherited[Map.get(&1, :session_id)]))
      |> Enum.reject(&is_nil/1)

    spaces =
      if space_ids == [],
        do: %{},
        else:
          Map.new(
            Repo.all(
              from(s in Space,
                where: s.organization_id == ^org and s.id in ^space_ids,
                select:
                  struct(s, [
                    :id,
                    :organization_id,
                    :branch_id,
                    :name,
                    :mode,
                    :capacity,
                    :color,
                    :archived_at
                  ])
              )
            ),
            &{&1.id, &1}
          )

    Enum.map(rows, fn row ->
      space = spaces[row.space_id || inherited[Map.get(row, :session_id)]]
      Map.merge(row, %{space: space, room: space && space.name})
    end)
  end

  def check(org, rows, opts \\ [])
  def check(_, [], _), do: {:ok, []}

  def check(org, rows, opts) do
    {context, pairs, existing} = prepare(org, rows, opts)
    validate(context, pairs, existing)
  end

  def report(org, rows, opts \\ [])
  def report(_, [], _), do: []

  def report(org, rows, opts) do
    {context, pairs, existing} = prepare(org, rows, opts)

    {reviewed, _} =
      Enum.map_reduce(pairs, existing, fn {row, span}, busy ->
        case resolve(context, row, span, busy) do
          {:ok, id} ->
            {Map.merge(row, %{space_id: id, error: nil}), [Map.put(span, :space_id, id) | busy]}

          {:error, {:space, message}} ->
            {Map.put(row, :error, message), busy}
        end
      end)

    reviewed
  end

  defp prepare(org, rows, opts) do
    ids = Enum.map(rows, & &1.branch_id) |> Enum.uniq() |> Enum.sort()
    context = load(org, ids, opts[:lock])
    spans = Enum.map(rows, &span/1)
    left = Enum.min(Enum.map(spans, & &1.left), DateTime)
    right = Enum.max(Enum.map(spans, & &1.right), DateTime)
    existing = reservations(org, ids, left, right, opts)
    {context, Enum.zip(rows, spans), existing}
  end

  def validate_settings(org, ids, service \\ nil) do
    existing = reservations(org, ids, DateTime.utc_now(), nil, [])
    affected = Enum.filter(existing, &(is_nil(service) or &1.service_id == service))

    if affected == [] do
      :ok
    else
      context = load(org, ids, false)

      conflicts =
        for row <- affected,
            {:error, {:space, message}} <- [
              resolve(context, row, row, List.delete(existing, row))
            ],
            do:
              {row.space_id, message,
               %{
                 org: org,
                 branch: row.branch_id,
                 day: Schedule.local_date(row.starts_at, context.branches[row.branch_id])
               }}

      case conflicts do
        [] ->
          :ok

        [{id, _, _} | _] ->
          {:error,
           {:space_conflict, id, Enum.map_join(conflicts, " · ", &elem(&1, 1)),
            Enum.map(conflicts, &elem(&1, 2)) |> Enum.uniq()}}
      end
    end
  end

  defp load(org, ids, lock?) do
    branches =
      from(b in Branch,
        where: b.organization_id == ^org and b.id in ^ids,
        order_by: b.id,
        select_merge: %{opening_hours: b.opening_hours}
      )

    branches = if lock?, do: lock(branches, "FOR SHARE"), else: branches
    branches = Map.new(Repo.all(branches), &{&1.id, &1})
    # Never upgrade the shared branch lock held by scheduling commands.
    # After waiting on the ordered space locks, read reservations in a fresh statement.
    if lock? do
      Repo.all(
        from(s in Directory.query(org, ids),
          order_by: s.id,
          select: s.id,
          lock: "FOR NO KEY UPDATE"
        )
      )
    end

    %{
      branches: branches,
      spaces:
        Map.new(
          ids,
          &{&1, Directory.settings(org, &1, availability: true, compatibility_only: true)}
        ),
      services: Directory.available_services(org, ids)
    }
  end

  defp validate(context, pairs, existing) do
    Enum.reduce_while(pairs, {:ok, [], existing}, fn {row, span}, {:ok, acc, busy} ->
      case resolve(context, row, span, busy) do
        {:ok, id} ->
          {:cont,
           {:ok, [Map.put(row, :space_id, id) | acc], [Map.put(span, :space_id, id) | busy]}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, rows, _} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp resolve(context, row, span, busy) do
    branch = context.branches[row.branch_id]
    spaces = Map.get(context.spaces, row.branch_id, [])
    options = Ritmica.Spaces.Selection.compatible(spaces, row.service_id)
    selected = Map.get(row, :space_id)

    space =
      if selected in [nil, ""] do
        if length(options) == 1, do: hd(options)
      else
        Enum.find(options, &(&1.id == selected or Integer.to_string(&1.id) == selected))
      end

    reason =
      cond do
        is_nil(branch) ->
          "Локация недоступна"

        row.service_id not in Map.get(context.services, row.branch_id, []) ->
          "Услуга недоступна в этой локации"

        spaces == [] and selected in [nil, ""] ->
          nil

        options == [] ->
          "Нет подходящих пространств для этой услуги"

        is_nil(space) and selected in [nil, ""] ->
          "Выберите пространство"

        is_nil(space) ->
          "Выбранное пространство недоступно для этой услуги"

        true ->
          conflict(branch, space, span, busy)
      end

    if reason do
      date =
        if branch,
          do: local(Map.get(row, :starts_at) || span.left, branch, "%d.%m.%Y %H:%M"),
          else: ""

      {:error, {:space, "#{date} · #{reason}"}}
    else
      {:ok, space && space.id}
    end
  end

  defp span(row) do
    {left, right} =
      Schedule.occupied_span(row.starts_at, row.ends_at, %{
        buffer_before_minutes: Map.get(row, :buffer_before_minutes) || 0,
        buffer_after_minutes: Map.get(row, :buffer_after_minutes) || 0
      })

    %{left: left, right: right, seats: Map.get(row, :capacity) || Map.get(row, :seats) || 1}
  end

  defp conflict(branch, space, span, busy) do
    overlap = Enum.filter(busy, &(&1.space_id == space.id and overlaps?(span, &1.left, &1.right)))
    closure = Enum.find(space.closures, &overlaps?(span, &1.starts_at, &1.ends_at))
    hours = if space.hours_mode == :custom, do: space.weekly_hours, else: branch.opening_hours
    calendar = %{branch | opening_hours: hours}

    cond do
      closure ->
        "#{space.name} закрыт до #{local(closure.ends_at, branch, "%d.%m %H:%M")}"

      hours &&
          !Schedule.fits?(calendar, {span.left, span.right}, &Schedule.branch_hours(calendar, &1)) ->
        "#{space.name} закрыт в это время"

      space.mode == :exclusive and overlap != [] ->
        first = hd(overlap)

        "#{space.name} занят с #{local(first.left, branch, "%H:%M")} до #{local(first.right, branch, "%H:%M")}"

      space.capacity && peak(overlap) + span.seats > space.capacity ->
        "#{space.name} · Свободно #{max(0, space.capacity - peak(overlap))} из #{space.capacity}, требуется #{span.seats}"

      true ->
        nil
    end
  end

  defp local(dt, branch, format),
    do: Calendar.strftime(DateTime.shift_zone!(dt, branch.time_zone), format)

  defp overlaps?(span, left, right),
    do: DateTime.before?(span.left, right) and DateTime.before?(left, span.right)

  def peak(rows) do
    rows
    |> Enum.flat_map(fn r ->
      [
        {DateTime.to_unix(r.left, :microsecond), r.seats},
        {DateTime.to_unix(r.right, :microsecond), -r.seats}
      ]
    end)
    |> Enum.sort()
    |> Enum.reduce({0, 0}, fn {_, delta}, {n, peak} -> {n + delta, max(peak, n + delta)} end)
    |> elem(1)
  end

  # Occupancy stores the actual staff span including buffers. Never add them twice.
  def reservations(org, ids, left, right, opts \\ []) do
    queries =
      for {schema, excluded} <- [
            {Session, opts[:exclude_sessions] || []},
            {Booking, opts[:exclude_bookings] || []},
            {BookingReservations, opts[:exclude_reservations] || []}
          ] do
        query =
          from(r in schema,
            join: o in Occupancy,
            on: o.id == r.occupancy_id and o.organization_id == r.organization_id,
            where:
              r.organization_id == ^org and r.branch_id in ^ids and not is_nil(r.space_id) and
                r.id not in ^excluded and o.active and o.ends_at > ^left,
            select: %{
              id: r.id,
              branch_id: r.branch_id,
              service_id: r.service_id,
              space_id: r.space_id,
              starts_at: r.starts_at,
              left: o.starts_at,
              right: o.ends_at
            }
          )

        query = if right, do: where(query, [_, o], o.starts_at < ^right), else: query

        query =
          case schema do
            Session ->
              from(r in query, where: is_nil(r.cancelled_at), select_merge: %{seats: r.capacity})

            Booking ->
              from(r in query,
                where: is_nil(r.session_id) and r.status in [:confirmed, :completed],
                select_merge: %{seats: r.seats}
              )

            BookingReservations ->
              from(r in query,
                where: is_nil(r.cancelled_at) and is_nil(r.converted_booking_id),
                select_merge: %{seats: type(^1, :integer)}
              )
          end

        query
      end

    # Keep every overlapping reservation, including equal intervals from different sources.
    [sessions, bookings, reservations] = queries
    reservations |> union_all(^bookings) |> union_all(^sessions) |> Repo.all()
  end
end
