defmodule Ritmica.Reports.VisitCohorts do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Repo, Reports}
  alias Ritmica.Catalog.Service
  alias Ritmica.LocalTime, as: Calendar
  alias Ritmica.Scheduling.{Booking, Session}

  @cards [16, 18, 20, 25, 27, 29, 34, 49, 50]
  def cards, do: @cards

  def read(member, branches, days, number, filters, observed_at) do
    ids = Enum.map(branches, & &1.id)
    zones = Map.new(branches, &{&1.id, &1.time_zone})
    horizon = if number in [27, 29], do: 180, else: 90
    last_day = Date.add(days.last, horizon + 1)
    cutoff = DateTime.new!(last_day, ~T[23:59:59], "Etc/UTC")
    finish = if DateTime.before?(observed_at, cutoff), do: observed_at, else: cutoff

    visits = history(ids, finish)

    subjects =
      for {_, [first | rest]} <- Enum.group_by(visits, & &1.customer),
          local = DateTime.shift_zone!(first.at, zones[first.branch_id]),
          date = DateTime.to_date(local),
          date in days,
          match_filter?(first, local, filters),
          do: {first, date, rest}

    windows =
      case number do
        27 -> [30, 60, 90, 180]
        29 -> [30, 90, 180]
        25 -> [30, 60, 90]
        _ -> [90]
      end

    money =
      if number in [29, 50] do
        clients = Enum.map(subjects, fn {v, _, _} -> v.customer end)

        from([e, a, c] in Ritmica.Payments.Queries.scoped_cash_entries(member),
          where: c.person_id in ^clients and c.branch_id in ^ids and e.inserted_at <= ^finish,
          select: {c.person_id, e.inserted_at, e.currency, e.kind, e.amount_minor}
        )
        |> Repo.all()
        |> Enum.group_by(&elem(&1, 0))
      else
        %{}
      end

    rows =
      for window <- windows,
          {first, date, rest} <- subjects,
          Date.diff(Calendar.local_date(observed_at, %{time_zone: zones[first.branch_id]}), date) >
            window,
          return_days =
            rest
            |> Enum.map(&Calendar.local_date(&1.at, %{time_zone: zones[first.branch_id]}))
            |> Enum.filter(&(Date.diff(&1, date) in 0..window))
            |> Enum.uniq(),
          {series, unit, value} <- values(number, first, date, return_days, window, zones, money),
          do: %{
            id: first.id,
            branch_id: first.branch_id,
            at: first.at,
            series: series,
            unit: unit,
            value: value,
            denominator: 1,
            window_days: window
          }

    mature_counts =
      Map.new(windows, fn window ->
        count =
          Enum.count(subjects, fn {first, date, _} ->
            today = Calendar.local_date(observed_at, %{time_zone: zones[first.branch_id]})
            Date.diff(today, date) > window
          end)

        {window, count}
      end)

    totals =
      for total <- Reports.CardQuery.totals(rows) do
        Map.merge(total, %{
          sample_size: total.denominator,
          comparison_note: if(total.denominator < 15, do: "Мало данных для сравнения")
        })
      end

    %{
      rows: Enum.sort_by(rows, &{&1.branch_id, &1.id, &1.series}),
      cohort_size: length(subjects),
      mature_counts: mature_counts,
      observation_days: windows,
      totals: totals,
      state:
        cond do
          subjects == [] -> :no_history
          rows == [] -> :immature_cohort
          Enum.all?(totals, &(&1.sample_size < 15)) -> :small_sample
          true -> :available
        end
    }
  end

  @doc false
  def history(ids, finish) do
    from(v in Reports.attended(Booking),
      join: s in Service,
      on: s.organization_id == v.organization_id and s.id == v.service_id,
      left_join: g in Session,
      on: g.organization_id == v.organization_id and g.id == v.session_id,
      left_join: pass in Ritmica.Payments.Visit,
      on: pass.organization_id == v.organization_id and pass.booking_id == v.id,
      where:
        v.organization_id == ^Repo.organization_id() and v.branch_id in ^ids and
          v.starts_at <= ^finish,
      join: person in Ritmica.Customers.Customer,
      on: person.id == v.customer_id and person.organization_id == v.organization_id,
      order_by: [person.person_id, v.starts_at, v.id],
      select: %{
        id: v.id,
        currency: v.currency,
        price: v.price_minor,
        seats: v.seats,
        base: fragment("(?->'discount'->>'base_minor')::bigint", v.terms),
        at: v.starts_at,
        customer: person.person_id,
        branch_id: v.branch_id,
        service: v.service_id,
        category: s.category_id,
        performer: coalesce(v.performer_id, g.performer_id),
        source: v.source,
        pass_status: pass.status,
        admission: fragment("?->>'active_pass_only' = 'true'", v.terms),
        discount: fragment("?->'discount' IS NOT NULL", v.terms)
      }
    )
    |> Repo.all()
  end

  @doc false
  def match_filter?(v, local, f) do
    day_type = if Date.day_of_week(DateTime.to_date(local)) <= 5, do: "weekday", else: "weekend"

    (is_nil(f["service_ids"]) or v.service in f["service_ids"]) and
      (is_nil(f["category_ids"]) or v.category in f["category_ids"]) and
      (is_nil(f["hours"]) or local.hour in f["hours"]) and f["day_type"] in [nil, day_type]
  end

  defp values(n, v, date, _days, window, zones, money) when n in [29, 50] do
    entries = Map.get(money, v.customer, [])

    eligible =
      for {_, at, currency, kind, amount} <- entries,
          not DateTime.before?(at, v.at),
          Date.diff(Calendar.local_date(at, %{time_zone: zones[v.branch_id]}), date) in 0..window,
          do: {currency, if(kind == :refund, do: -amount, else: amount)}

    sums =
      Enum.reduce(eligible, %{v.currency => 0}, fn {key, value}, acc ->
        Map.update(acc, key, value, &(&1 + value))
      end)

    depth = if v.base && v.base > 0, do: round(100 * (1 - v.price / (v.base * v.seats))), else: 0
    series = if n == 29, do: "LTV_#{window}d", else: "discount_#{depth}_#{window}d"
    for {currency, value} <- sums, do: {series, currency, value}
  end

  defp values(n, v, date, days, window, _, _),
    do:
      for(
        {series, returned} <- measure(n, v, date, days, window),
        do: {series, "customers", if(returned, do: 1, else: 0)}
      )

  defp measure(18, _, date, days, _) do
    count = length(Enum.uniq([date | days]))
    for n <- [2, 3, 5, 10], do: {"visit_day_#{n}", count >= n}
  end

  defp measure(n, v, _, days, window) do
    series =
      case n do
        16 -> "returned"
        20 -> "service_#{v.service}"
        25 -> "source_#{v.source}"
        27 -> "returned"
        34 -> "performer_#{v.performer}"
        49 -> if v.discount, do: "discount", else: "full_price"
      end

    [{"#{series}_#{window}d", days != []}]
  end
end
