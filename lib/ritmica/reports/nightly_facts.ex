defmodule Ritmica.Reports.NightlyFacts do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Repo, Reports}
  alias Ritmica.Reports.{CardQuery, Finance, Nightly}
  alias Ritmica.LocalTime, as: Calendar
  alias Ritmica.Scheduling.{Booking, Session}

  def visit_days(b, days, now) do
    {l, r} = Reports.bounds(days, b)

    visits =
      Repo.all(
        from(v in Reports.attended(Reports.cohort(b, l, r)),
          where: v.starts_at <= ^now,
          select: {v.starts_at, v.customer_id}
        )
      )

    grouped = Enum.group_by(visits, fn {at, _} -> Calendar.local_date(at, b) end, &elem(&1, 1))
    for day <- days, do: {day, %{"visits" => grouped[day] || []}}
  end

  def daily(b, days, now) do
    {l, r} = Reports.bounds(days, b)
    right = Enum.min([r, now], DateTime)

    personal =
      for {day, items} <- Reports.personal_intervals(b, days, l, r),
          {_performer, {start, stop}, occupied} <- items,
          {hour, at, a, z} <- CardQuery.hour_slices(day, b, start, stop),
          z = min(z, DateTime.to_unix(right, :microsecond)),
          z > a,
          busy = Enum.sum_by(occupied, fn {x, y} -> max(0, min(z, y) - max(a, x)) end),
          unused = (z - a - busy) / 1_000_000,
          unused >= 0,
          do: {day, [hour, "personal", DateTime.to_unix(at), unused]}

    counts =
      from(v in Reports.counted(Booking),
        where:
          v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            not is_nil(v.session_id) and v.status in [:confirmed, :completed, :no_show],
        group_by: v.session_id,
        select: %{id: v.session_id, taken: sum(v.seats)}
      )

    sessions =
      Repo.all(
        from(s in Session,
          left_join: c in subquery(counts),
          on: c.id == s.id,
          where:
            s.organization_id == ^b.organization_id and s.branch_id == ^b.id and
              is_nil(s.cancelled_at) and s.starts_at >= ^l and s.starts_at < ^right,
          select:
            {s.service_id, s.starts_at,
             coalesce(s.attendance_capacity, s.capacity) - type(coalesce(c.taken, 0), :integer)}
        )
      )

    groups =
      for {service, at, free} <- sessions,
          free >= 0,
          local = DateTime.shift_zone!(at, b.time_zone),
          do:
            {DateTime.to_date(local),
             [local.hour, "group_#{service}", DateTime.to_unix(at), free]}

    cohort =
      from(v in Reports.attended(Booking),
        where:
          v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            v.starts_at < ^right and v.ends_at > ^l
      )

    amounts = Finance.by_visit(cohort, :booking)

    visits =
      Repo.all(
        from(v in cohort,
          select:
            {v.id, v.customer_id, v.starts_at, v.ends_at, v.service_id, v.session_id, v.seats}
        )
      )

    clients =
      for {_, client, at, _, _, _, _} <- visits,
          not DateTime.before?(at, l),
          do: {Calendar.local_date(at, b), client}

    clients = Enum.group_by(clients, &elem(&1, 0), &elem(&1, 1))

    paid =
      for {id, _, at, finish, service, session, seats} <- visits,
          {currency, money} <- amounts[id] || %{},
          money.net_minor > 0,
          sample <-
            paid_samples(
              b,
              days,
              at,
              finish,
              service,
              session,
              seats,
              currency,
              money.net_minor,
              right
            ),
          do: sample

    empty = Enum.group_by(personal ++ groups, &elem(&1, 0), &elem(&1, 1))
    samples = Enum.group_by(paid, &elem(&1, 0), &elem(&1, 1))

    for day <- days,
        do:
          {day,
           %{
             "visits" => clients[day] || [],
             "empty" => empty[day] || [],
             "paid" => samples[day] || []
           }}
  end

  # Allocate a personal visit spanning two hours in proportion to its duration.
  # Rounding cumulative shares preserves the original amount in minor units.
  defp paid_samples(b, days, at, _finish, service, session, seats, currency, amount, _)
       when not is_nil(session) do
    local = DateTime.shift_zone!(at, b.time_zone)
    day = DateTime.to_date(local)

    if day in days and seats > 0,
      do: [{day, [local.hour, "group_#{service}", currency, amount, seats]}],
      else: []
  end

  defp paid_samples(b, days, at, finish, _, nil, _, currency, amount, right) do
    start = DateTime.to_unix(at, :microsecond)
    stop = DateTime.to_unix(finish, :microsecond)
    first = Enum.max([days.first, Calendar.local_date(at, b)], Date)
    last = Enum.min([days.last, Calendar.local_date(finish, b)], Date)

    for day <- Date.range(first, last, 1),
        {l, r} = Calendar.bounds(day, b),
        a = max(start, DateTime.to_unix(l, :microsecond)),
        z =
          Enum.min([
            stop,
            DateTime.to_unix(r, :microsecond),
            DateTime.to_unix(right, :microsecond)
          ]),
        z > a,
        {hour, _, x, y} <- CardQuery.hour_slices(day, b, a, z),
        do:
          {day,
           [
             hour,
             "personal",
             currency,
             div(amount * (y - start), stop - start) - div(amount * (x - start), stop - start),
             (y - x) / 1_000_000
           ]}
  end

  def read([b] = branches, days, 30, filters, now) do
    as_of = Enum.min([days.last, Calendar.local_date(now, b)], Date)

    with %{"live_from" => live_from} <- Nightly.boundary(b),
         first_live = Date.from_iso8601!(live_from),
         true <- Date.compare(as_of, first_live) != :gt do
      rows = Nightly.contact_rows(b, as_of, first_live, now)

      contacts_result(rows, rows != [] or contact_history?([b], as_of))
    else
      _ -> combined(branches, days, 30, filters, now)
    end
  end

  def read(branches, days, n, filters, now), do: combined(branches, days, n, filters, now)

  defp contact_history?(branches, last) do
    Enum.any?(branches, fn b ->
      {_, right} = Calendar.bounds(last, b)

      Repo.exists?(
        from(v in Reports.attended(Booking),
          where:
            v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
              v.starts_at < ^right and v.starts_at <= ^DateTime.utc_now()
        )
      )
    end)
  end

  defp contacts_result([], true),
    do: %{
      rows: [],
      totals: [%{series: "contact", unit: "customers", value: 0, denominator: nil}],
      state: :available
    }

  defp contacts_result(rows, _),
    do: %{
      rows: rows,
      totals: CardQuery.totals(rows),
      state: if(rows == [], do: :no_history, else: :available)
    }

  defp combined(branches, days, n, filters, now) do
    sources =
      for b <- branches do
        case Nightly.boundary(b) do
          nil ->
            Nightly.ensure_queued(b, now)
            {b, :updating, []}

          marker ->
            {status, data} = Nightly.data(b, days.first, days.last, now, marker, n)
            {b, status, data}
        end
      end

    {rows, missing} =
      if n == 30, do: contacts(sources, days.last, now), else: estimates(sources, days, filters)

    state =
      cond do
        Enum.any?(sources, fn {_, s, _} -> s == :updating end) -> :updating
        missing > 0 and rows == [] -> :no_paid_analogues
        rows == [] -> :no_history
        true -> :available
      end

    %{
      rows: rows,
      totals: CardQuery.totals(rows),
      state: state,
      unpriced_intervals: missing,
      estimate: n == 63
    }
  end

  defp contacts(sources, last, now) do
    clients =
      for {b, _, data} <- sources,
          {day, facts} <- data,
          client <- facts["visits"] || facts[:visits] || [],
          do: {client, {day, b}}

    rows =
      for {client, history} <- Enum.group_by(clients, &elem(&1, 0), &elem(&1, 1)),
          ordered =
            history
            |> Enum.sort_by(fn {d, b} -> {Date.to_gregorian_days(d), b.id} end),
          length(ordered) >= 3,
          {recent, b} = List.last(ordered),
          as_of = Enum.min([last, Calendar.local_date(now, b)], Date),
          gap = Date.diff(as_of, recent),
          normal = median_gap(ordered),
          gap > normal do
        {at, _} = Calendar.bounds(recent, b)

        CardQuery.row(client, at, "contact", "customers", 1)
        |> Map.merge(%{branch_id: b.id, customer_id: client, gap_days: gap, median_days: normal})
      end

    {Enum.sort_by(rows, &{-(&1.gap_days - &1.median_days), &1.customer_id}), 0}
  end

  defp median_gap(ordered) do
    gaps =
      ordered
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [{a, _}, {b, _}] -> Date.diff(b, a) end)
      |> Enum.sort()

    size = length(gaps)
    (Enum.at(gaps, div(size - 1, 2)) + Enum.at(gaps, div(size, 2))) / 2
  end

  defp estimates(sources, days, f) do
    Enum.reduce(sources, {[], 0}, fn {b, _, data}, {rows, missing} ->
      prices =
        for {day, facts} <- data,
            [hour, kind, currency, amount, basis] <- facts["paid"] || [],
            do: {{Date.day_of_week(day), hour, kind}, {currency, amount, basis}}

      prefix =
        for {_, facts} <- data,
            [weekday, h, k, c, a, u] <- facts["rates"] || [],
            do: {{weekday, h, k}, {c, a, u}}

      prices = prefix ++ prices

      rates =
        Enum.group_by(prices, &elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {k, values} ->
          {k,
           Enum.reduce(values, %{}, fn {cur, a, d}, acc ->
             Map.update(acc, cur, {a, d}, fn {x, y} -> {x + a, y + d} end)
           end)}
        end)

      windows =
        for {day, facts} <- data,
            day in days,
            weekday = Date.day_of_week(day),
            f["day_type"] in [nil, if(weekday <= 5, do: "weekday", else: "weekend")],
            [hour, kind, ts, qty] <- facts["empty"] || [],
            is_nil(f["hours"]) or hour in f["hours"],
            do: {kind, ts, qty, Map.get(rates, {weekday, hour, kind}, %{})}

      Enum.reduce(windows, {rows, missing}, fn {kind, ts, qty, matching}, {acc, count} ->
        added =
          for {cur, {amount, basis}} <- matching,
              do:
                CardQuery.row(
                  b.id,
                  DateTime.from_unix!(ts),
                  "estimated_#{kind}",
                  cur,
                  round(qty * amount / basis)
                )
                |> Map.put(:branch_id, b.id)

        {added ++ acc, count + if(added == [] and qty > 0, do: 1, else: 0)}
      end)
    end)
  end
end
