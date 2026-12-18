defmodule Ritmica.Reports.DailyFacts do
  @moduledoc "Daily values shared by historical snapshots and the live range."
  import Ecto.Query
  alias Ritmica.Reports.Summary
  alias Ritmica.Repo
  alias Ritmica.Reports.{CardRows, Finance}
  alias Ritmica.LocalTime, as: Calendar
  alias Ritmica.Scheduling.ReportFacts

  def visit_days(b, days, now) do
    {l, r} = Summary.bounds(days, b)

    visits =
      Repo.all(
        from(v in Ritmica.VisitFacts.attended(ReportFacts.cohort(b, l, r)),
          where: v.starts_at <= ^now,
          select: {v.starts_at, v.customer_id}
        )
      )

    grouped = Enum.group_by(visits, fn {at, _} -> Calendar.local_date(at, b) end, &elem(&1, 1))
    for day <- days, do: {day, %{"visits" => grouped[day] || []}}
  end

  def daily(b, days, now) do
    {l, r} = Summary.bounds(days, b)
    right = Enum.min([r, now], DateTime)

    personal =
      for {day, items} <- ReportFacts.personal_intervals(b, days, l, r),
          {_performer, {start, stop}, occupied} <- items,
          {hour, at, a, z} <- CardRows.hour_slices(day, b, start, stop),
          z = min(z, DateTime.to_unix(right, :microsecond)),
          z > a,
          busy = Enum.sum_by(occupied, fn {x, y} -> max(0, min(z, y) - max(a, x)) end),
          unused = (z - a - busy) / 1_000_000,
          unused >= 0,
          do: {day, [hour, "personal", DateTime.to_unix(at), unused]}

    sessions = ReportFacts.group_vacancies(b, l, right)

    groups =
      for {service, at, free} <- sessions,
          free >= 0,
          local = DateTime.shift_zone!(at, b.time_zone),
          do:
            {DateTime.to_date(local),
             [local.hour, "group_#{service}", DateTime.to_unix(at), free]}

    cohort = ReportFacts.attended_during(b, l, right)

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
        {hour, _, x, y} <- CardRows.hour_slices(day, b, a, z),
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
end
