defmodule Ritmica.Reports.CardQuery do
  @moduledoc "Scoped rows and totals shared by report cards, drill-down and XLSX."
  import Ecto.Query
  alias Ritmica.{Access, Blocks, CRM, Permissions, Repo, Reports}
  alias Ritmica.Catalog.Service
  alias Ritmica.Payments.Queries
  alias Ritmica.Reports.{Analytics, Catalog}
  alias Ritmica.Scheduling.{Booking, Scope, Session}

  @financial [1, 2, 4, 5, 14, 15, 29, 37, 48, 50, 52, 54, 55, 57, 60, 63]
  @operations [
    1,
    2,
    3,
    4,
    5,
    7,
    8,
    9,
    10,
    13,
    14,
    15,
    33,
    37,
    39,
    40,
    41,
    42,
    43,
    44,
    45,
    46,
    47,
    48,
    52,
    54,
    55,
    57,
    58,
    60
  ]
  @cohorts Ritmica.Reports.VisitCohorts.cards()
  @external [26]
  @unmodeled [11, 12, 35, 56, 59]
  @filters ~w(branch_ids service_ids category_ids day_type hours cash_kinds)
  def read(actor, org, number, %Date{} = first, %Date{} = last, filters \\ %{}) do
    Analytics.snapshot(fn ->
      Access.run_in_block(actor, org, :reports, :reports_and_payroll, fn member ->
        read_for_member(member, number, first, last, filters)
      end)
    end)
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :calculation_failed}
  end

  @doc false
  def read_for_member(member, number, first, last, filters) do
    with {:ok, card, days, branches} <- authorize(member, number, first, last, filters) do
      previous = Date.range(Date.add(first, -Enum.count(days)), Date.add(first, -1))
      current = period(member, branches, days, number, filters)

      current =
        if number in [30, 63] do
          Map.put(
            current,
            :nightly_cutoffs,
            Map.new(branches, fn b ->
              {b.id, (Ritmica.Reports.Nightly.boundary(b) || %{})["cutoff"]}
            end)
          )
        else
          current
        end

      {:ok,
       Map.merge(current, %{
         card: card,
         first: first,
         last: last,
         zones: Map.new(branches, &{&1.id, &1.time_zone}),
         filters: filters,
         applied_filters: Map.take(filters, applicable(number)),
         applicable_filters: applicable(number),
         comparison:
           Map.merge(
             Map.drop(period(member, branches, previous, number, filters), [:rows]),
             %{first: previous.first, last: previous.last}
           ),
         updated_at: DateTime.utc_now()
       })}
    else
      nil -> {:error, :unknown_report}
      error -> error
    end
  end

  @doc false
  def authorize(member, number, %Date{} = first, %Date{} = last, filters) do
    with :ok <- CRM.staff_manager(member),
         %{} = card <- Catalog.get(number),
         {:ok, days} <- Reports.validate_period(first, last),
         :ok <- valid_filters(filters),
         {:ok, branches} <-
           Reports.select_branches(
             Repo.all(Scope.with_schedule_mode(Access.branches(member))),
             Map.get(filters, "branch_ids", :all)
           ),
         :ok <- money_access(member, number) do
      {:ok, card, days, branches}
    else
      nil -> {:error, :unknown_report}
      error -> error
    end
  end

  def authorize(_, _, _, _, _), do: {:error, :invalid_period}

  defp money_access(member, n) when n in [21, 22, 23, 24] do
    cond do
      not Blocks.enabled?(member.organization_id, :advertising) ->
        :ok

      not Permissions.available?(member, :manage) ->
        {:error, :forbidden}

      n != 22 and
          not (Permissions.available?(member, :finance) and
                   Blocks.enabled?(member.organization_id, :payments)) ->
        {:error, :forbidden}

      true ->
        :ok
    end
  end

  defp money_access(member, n) when n in [32, 39, 40, 41, 42, 43, 44, 45, 46, 47, 58] do
    if Permissions.available?(member, :finance) and
         Blocks.enabled?(member.organization_id, :passes_and_gift_cards) and
         (n not in [39, 40, 41, 43, 45, 58] or Blocks.enabled?(member.organization_id, :payments)),
       do: :ok,
       else: {:error, :forbidden}
  end

  defp money_access(member, n) when n in @financial do
    if Permissions.available?(member, :finance) and
         Blocks.enabled?(member.organization_id, :payments), do: :ok, else: {:error, :forbidden}
  end

  defp money_access(_, _), do: :ok

  defp valid_filters(f) when is_map(f) do
    valid =
      Map.keys(f) -- @filters == [] and
        Enum.all?(~w(branch_ids category_ids service_ids), fn k ->
          not Map.has_key?(f, k) or
            (is_list(f[k]) and Enum.all?(f[k], &(is_integer(&1) and &1 > 0)))
        end) and
        f["day_type"] in [nil, "weekday", "weekend"] and
        (is_nil(f["hours"]) or (is_list(f["hours"]) and Enum.all?(f["hours"], &(&1 in 0..23)))) and
        (is_nil(f["cash_kinds"]) or
           (is_list(f["cash_kinds"]) and Enum.all?(f["cash_kinds"], &(&1 in ~w(charge refund)))))

    if valid, do: :ok, else: {:error, :invalid_filters}
  end

  defp valid_filters(_), do: {:error, :invalid_filters}

  defp applicable(n) when n in [4, 40, 54, 60], do: ~w(branch_ids day_type hours cash_kinds)
  defp applicable(n) when n in [7, 8, 9, 10], do: ~w(branch_ids day_type hours)
  defp applicable(n) when n in [41, 42, 43, 46, 47], do: ~w(branch_ids)
  defp applicable(37), do: ~w(branch_ids day_type hours)
  defp applicable(63), do: ~w(branch_ids day_type hours)
  defp applicable(n) when n in [19, 21, 22, 23, 24, 30, 45, 58], do: ~w(branch_ids)
  defp applicable(n) when n in [1, 39, 57], do: @filters
  defp applicable(_), do: @filters -- ["cash_kinds"]

  defp period(member, branches, days, n, filters) when n in @operations do
    rows =
      Enum.flat_map(branches, fn branch ->
        {left, right} = Reports.bounds(days, branch)

        facts(n, member, branch, left, right, filters)
        |> Enum.filter(fn row ->
          local = DateTime.shift_zone!(row.at, branch.time_zone)
          weekday = Date.day_of_week(DateTime.to_date(local)) <= 5

          day_type = if weekday, do: "weekday", else: "weekend"

          ("day_type" not in applicable(n) or filters["day_type"] in [nil, day_type]) and
            ("hours" not in applicable(n) or filters["hours"] == nil or
               local.hour in filters["hours"])
        end)
        |> Enum.map(&Map.put(&1, :branch_id, branch.id))
      end)
      |> Enum.sort_by(&{&1.at, &1.branch_id, &1.id, &1.series})

    zones = Map.new(branches, &{&1.id, &1.time_zone})

    buckets =
      rows
      |> Enum.group_by(fn r ->
        date = r.at |> DateTime.shift_zone!(zones[r.branch_id]) |> DateTime.to_date()
        if n in [2, 3, 40, 43, 47], do: Date.beginning_of_month(date), else: date
      end)
      |> Enum.sort()
      |> Enum.map(fn {day, entries} -> %{day: day, totals: totals(entries)} end)

    sums = totals(rows)

    net_cash =
      if n in [1, 4, 57],
        do:
          Enum.reduce(rows, %{}, fn r, acc ->
            if r.series in ["charge", "refund"] do
              delta = if r.series == "refund", do: -r.value, else: r.value
              Map.update(acc, r.unit, delta, &(&1 + delta))
            else
              acc
            end
          end)

    %{
      rows: rows,
      totals: sums,
      net_cash: net_cash,
      buckets: buckets,
      state: if(rows == [], do: :no_history, else: :available)
    }
  end

  defp period(_, branches, days, n, f) when n in [30, 63],
    do: Ritmica.Reports.NightlyFacts.read(branches, days, n, f, DateTime.utc_now())

  defp period(_, branches, days, n, f) when n in [19, 31, 32, 36],
    do: Ritmica.Reports.CustomerActivity.read(branches, days, n, f)

  defp period(_, branches, days, 28, f) do
    visits =
      Enum.flat_map(branches, fn b ->
        {left, right} = Reports.bounds(days, b)
        q = Reports.cohort(b, left, right) |> Reports.attended() |> services(f, b.organization_id)

        from(v in q,
          join: p in Ritmica.Customers.Customer,
          on: p.id == v.customer_id and p.organization_id == v.organization_id,
          select: {v.id, p.person_id, v.starts_at}
        )
        |> Repo.all()
        |> Enum.flat_map(fn {id, c, at} ->
          local = DateTime.shift_zone!(at, b.time_zone)
          day = DateTime.to_date(local)
          kind = if Date.day_of_week(day) <= 5, do: "weekday", else: "weekend"

          if f["day_type"] in [nil, kind] and (is_nil(f["hours"]) or local.hour in f["hours"]) do
            for {series, date} <- [
                  {"MAU", Date.beginning_of_month(day)},
                  {"WAU", Date.beginning_of_week(day)}
                ],
                do:
                  {c, Map.put(row(id, at, "#{series} #{date}", "customers", 1), :branch_id, b.id)}
          else
            []
          end
        end)
      end)

    rows =
      visits
      |> Enum.sort_by(fn {_, r} -> {r.at, r.id} end)
      |> Enum.uniq_by(fn {c, r} -> {c, r.series} end)
      |> Enum.map(&elem(&1, 1))

    %{rows: rows, totals: totals(rows), state: if(rows == [], do: :no_history, else: :available)}
  end

  defp period(member, branches, days, n, filters) when n in @cohorts do
    Ritmica.Reports.VisitCohorts.read(member, branches, days, n, filters, DateTime.utc_now())
  end

  defp period(member, branches, days, n, _) when n in [21, 22, 23, 24],
    do: Ritmica.Reports.Advertising.read(member, branches, days, n)

  defp period(_, _, _, n, _) do
    state =
      cond do
        n in @external -> :external_source_required
        n in @unmodeled -> :not_applicable
        n in [17, 38, 51, 61, 62] -> :events_required
        true -> :method_pending
      end

    %{rows: [], totals: [], state: state}
  end

  @doc false
  def totals(rows) do
    Enum.reduce(rows, %{}, fn row, acc ->
      key = {row.series, row.unit}

      Map.update(acc, key, {row.value, row.denominator}, fn {v, d} ->
        {v + row.value, if(d, do: d + row.denominator)}
      end)
    end)
    |> Enum.sort()
    |> Enum.map(fn {{series, unit}, {value, denominator}} ->
      %{series: series, unit: unit, value: value, denominator: denominator}
    end)
  end

  defp facts(1, m, b, l, r, f),
    do: facts(4, m, b, l, r, f) ++ facts(2, m, b, l, r, f) ++ facts(3, m, b, l, r, f)

  defp facts(n, _, branch, left, right, filters) when n in [7, 8, 9, 10] do
    first = Ritmica.Scheduling.Calendar.local_date(left, branch)
    last = Ritmica.Scheduling.Calendar.local_date(DateTime.add(right, -1, :microsecond), branch)
    days = Date.range(first, last)

    for {day, intervals} <- Reports.personal_intervals(branch, days, left, right),
        {performer, {a, b}, occupied} <- intervals,
        {hour, at, l, r} <- hour_slices(day, branch, a, b),
        is_nil(filters["hours"]) or hour in filters["hours"] do
      busy = Enum.sum_by(occupied, fn {x, y} -> max(0, min(y, r) - max(x, l)) end)

      bucket =
        case n do
          7 -> "branch_#{branch.id}"
          8 -> "day_#{Date.day_of_week(day)}_hour_#{hour}"
          9 -> "hour_#{hour}"
          10 -> if Date.day_of_week(day) <= 5, do: "weekday", else: "weekend"
        end

      row(performer, at, bucket, "seconds", busy / 1_000_000, (r - l) / 1_000_000)
    end
  end

  defp facts(n, _, b, left, right, f) when n in [14, 15, 55] do
    Reports.cohort(b, left, right)
    |> services(f, b.organization_id)
    |> Ritmica.Reports.BookingBalances.read(n, DateTime.utc_now())
  end

  defp facts(52, member, branch, left, right, f) do
    working = facts(8, member, branch, left, right, f)
    prices = facts(48, member, branch, left, right, f)

    for r <- working ++ prices do
      local = DateTime.shift_zone!(r.at, branch.time_zone)
      key = "day_#{Date.day_of_week(DateTime.to_date(local))}_hour_#{local.hour}"
      %{r | series: if(r.series == "discount", do: "discount_#{key}", else: key)}
    end
  end

  defp facts(60, member, branch, left, right, f) do
    from([e, a, c] in Queries.scoped_cash_entries(member),
      where: c.branch_id == ^branch.id and e.inserted_at >= ^left and e.inserted_at < ^right,
      select:
        {e.id, e.inserted_at, a.kind, e.kind, e.amount_minor, e.currency,
         fragment("?->>'product'", a.package_terms)}
    )
    |> Repo.all()
    |> Enum.filter(fn {_, _, _, kind, _, _, _} ->
      f["cash_kinds"] == nil or to_string(kind) in f["cash_kinds"]
    end)
    |> Enum.map(fn {id, at, kind, op, amount, currency, item} ->
      product = item || if(kind == :package, do: "pass", else: "booking")
      row(id, at, "#{product}_#{op}", currency, amount)
    end)
  end

  defp facts(5, _, branch, left, right, f) do
    delivered =
      Reports.cohort(branch, left, right)
      |> Reports.attended()
      |> services(f, branch.organization_id)

    from(v in delivered,
      group_by: [
        v.session_id,
        v.currency,
        v.starts_at,
        v.ends_at,
        fragment("CASE WHEN ? IS NULL THEN ? END", v.session_id, v.id)
      ],
      select:
        {min(v.id), v.session_id, v.starts_at, v.ends_at, v.currency,
         type(sum(v.price_minor), :integer)}
    )
    |> Repo.all()
    |> Enum.map(fn {id, session, at, finish, currency, value} ->
      row(
        id,
        at,
        if(session, do: "group", else: "individual"),
        currency,
        value,
        DateTime.diff(finish, at, :second) / 3600
      )
    end)
  end

  defp facts(33, _, b, left, right, f) do
    individual =
      from(v in Reports.counted(Reports.cohort(b, left, right)),
        where: is_nil(v.session_id) and v.status in [:confirmed, :completed, :no_show],
        select: {v.id, v.starts_at, v.performer_id}
      )

    groups =
      from(s in Session,
        where:
          s.organization_id == ^b.organization_id and s.branch_id == ^b.id and
            is_nil(s.cancelled_at) and s.starts_at >= ^left and s.starts_at < ^right,
        select: {s.id, s.starts_at, s.performer_id}
      )

    for q <- [individual, groups],
        {id, at, p} <- Repo.all(services(q, f, b.organization_id)),
        do: row(id, at, "performer_#{p}", "sessions", 1)
  end

  defp facts(n, _, branch, left, right, _) when n in [41, 42, 43, 46, 47],
    do: Ritmica.Reports.PassFacts.read(n, branch, left, right)

  defp facts(40, member, branch, left, right, f) do
    facts(54, member, branch, left, right, f)
    |> Enum.map(fn row ->
      %{
        row
        | series: "pass_share",
          value: if(row.series == "package", do: row.value, else: 0),
          denominator: row.value
      }
    end)
  end

  defp facts(39, member, b, left, right, f) do
    arrivals =
      facts(44, member, b, left, right, f)
      |> Enum.filter(&(&1.value == 1))
      |> Enum.map(fn r ->
        %{
          r
          | series: "pass_visits",
            value: if(r.series == "pass", do: 1, else: 0),
            denominator: 1
        }
      end)

    facts(40, member, b, left, right, f) ++ arrivals
  end

  defp facts(45, member, b, left, right, _),
    do: Ritmica.Reports.PassFacts.customers(member, b, left, right)

  defp facts(37, member, b, left, right, _) do
    cash =
      from([e, _, c] in Queries.scoped_cash_entries(member),
        where: c.branch_id == ^b.id and e.inserted_at >= ^left and e.inserted_at < ^right,
        select: {e.id, e.actor_id, e.inserted_at, e.kind, e.currency, e.amount_minor}
      )
      |> Repo.all()
      |> Enum.map(fn {id, actor, at, kind, cur, value} ->
        row(id, at, "#{actor || "unattributed"}_#{kind}", cur, value)
      end)

    recorded =
      from(v in Booking,
        where:
          v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            v.inserted_at >= ^left and v.inserted_at < ^right and not is_nil(v.actor_id) and
            not v.payment_hold,
        select: {v.id, v.actor_id, v.inserted_at}
      )
      |> Repo.all()
      |> Enum.map(fn {id, actor, at} -> row(id, at, "#{actor}_booked", "bookings", 1) end)

    marks =
      from(e in Ritmica.Scheduling.Event,
        join: v in Booking,
        on: v.organization_id == e.organization_id and v.id == e.booking_id,
        where:
          e.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            not is_nil(e.actor_id) and
            e.kind in [:completed, :no_show, :attendance_changed, :attendance_corrected] and
            e.inserted_at >= ^left and e.inserted_at < ^right,
        select: {e.id, e.actor_id, e.inserted_at}
      )
      |> Repo.all()
      |> Enum.map(fn {id, actor, at} -> row(id, at, "#{actor}_attendance", "events", 1) end)

    cohort = Reports.cohort(b, left, right)
    actors = Repo.all(from(v in cohort, select: {v.id, v.actor_id})) |> Map.new()

    debts =
      for item <- Ritmica.Reports.BookingBalances.read(cohort, 55, DateTime.utc_now()),
          actor = actors[item.id],
          do: %{item | series: "#{actor}_debt"}

    history =
      from(v in Reports.attended(Booking),
        where:
          v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            v.starts_at <= ^DateTime.utc_now()
      )

    first =
      from(v in history,
        distinct: v.customer_id,
        order_by: [v.customer_id, v.starts_at, v.id],
        select: %{id: v.id, client: v.customer_id, actor: v.actor_id, at: v.starts_at}
      )

    newcomers =
      Repo.all(
        from(v in subquery(first), where: not is_nil(v.actor) and v.at >= ^left and v.at < ^right)
      )

    ids = Enum.map(newcomers, & &1.client)

    subsequent =
      Repo.all(
        from(v in history,
          where:
            v.customer_id in ^ids and v.starts_at >= ^left and
              v.starts_at < ^DateTime.add(right, 91, :day),
          select: {v.customer_id, v.starts_at}
        )
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    new_rows = for v <- newcomers, do: row(v.id, v.at, "#{v.actor}_new", "customers", 1)

    returns =
      for v <- newcomers, DateTime.diff(DateTime.utc_now(), v.at, :day) >= 90 do
        returned =
          Enum.any?(subsequent[v.client] || [], fn t ->
            DateTime.after?(t, v.at) and DateTime.diff(t, v.at, :second) <= 90 * 86400
          end)

        row(v.id, v.at, "#{v.actor}_returned_90d", "customers", if(returned, do: 1, else: 0), 1)
      end

    cash ++ recorded ++ marks ++ debts ++ new_rows ++ returns
  end

  defp facts(58, _, b, left, right, _) do
    cutoff = Enum.min([right, DateTime.utc_now()], DateTime)
    at = DateTime.add(cutoff, -1, :microsecond)

    if DateTime.before?(at, left) do
      []
    else
      certificates =
        from(e in Ritmica.Payments.CertificateEntry,
          join: card in Ritmica.Payments.Certificate,
          on: card.id == e.certificate_id and card.organization_id == e.organization_id,
          where:
            e.organization_id == ^b.organization_id and card.account_branch_id == ^b.id and
              e.inserted_at < ^cutoff,
          group_by: [card.id, card.currency],
          select: {card.id, card.currency, type(sum(e.delta_minor), :integer)}
        )
        |> Repo.all()
        |> Enum.map(fn {id, currency, remaining} ->
          row(id, at, "certificate_obligation", currency, remaining)
        end)

      certificates ++ Ritmica.Reports.PassFacts.read(58, b, left, right)
    end
  end

  defp facts(44, _, b, left, right, f) do
    query =
      from(v in Reports.counted(Reports.cohort(b, left, right)),
        left_join: usage in Ritmica.Payments.Visit,
        on: usage.organization_id == v.organization_id and usage.booking_id == v.id,
        where:
          v.status in [:confirmed, :completed, :no_show] and v.ends_at <= ^DateTime.utc_now(),
        select: {v.id, v.starts_at, v.attendance, v.terms, usage.status}
      )

    for {id, at, attendance, terms, status} <- Repo.all(services(query, f, b.organization_id)) do
      series =
        cond do
          terms["active_pass_only"] -> "free_admission"
          status in [:spent, :reserved] -> "pass"
          true -> "single"
        end

      row(id, at, series, "visits", if(attendance == :arrived, do: 1, else: 0), 1)
    end
  end

  defp facts(n, member, b, left, right, f) when n in [4, 54] do
    rows =
      from([e, a, c] in Queries.scoped_cash_entries(member),
        where: c.branch_id == ^b.id and e.inserted_at >= ^left and e.inserted_at < ^right,
        select: {e.id, e.inserted_at, e.currency, e.kind, e.amount_minor, a.kind, a.id}
      )
      |> Repo.all()

    for {id, at, currency, kind, amount, method, attempt} <- rows,
        f["cash_kinds"] == nil or to_string(kind) in f["cash_kinds"] do
      series = if n == 54, do: to_string(method), else: to_string(kind)

      row(id, at, series, currency, if(n == 54 and kind == :refund, do: -amount, else: amount))
      |> Map.put(:attempt_id, attempt)
    end
  end

  defp facts(57, m, b, l, r, f), do: facts(4, m, b, l, r, f) ++ facts(2, m, b, l, r, f)

  defp facts(13, _, b, left, right, f) do
    occupied =
      from(v in Reports.counted(Booking),
        where:
          v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            not is_nil(v.session_id) and v.status in [:confirmed, :completed, :no_show],
        group_by: v.session_id,
        select: %{id: v.session_id, seats: sum(v.seats)}
      )

    from(s in Session,
      left_join: o in subquery(occupied),
      on: o.id == s.id,
      where:
        s.series_id in subquery(
          from(series in Ritmica.Scheduling.Series,
            where: series.kind == :group,
            select: series.id
          )
        ) and
          s.organization_id == ^b.organization_id and s.branch_id == ^b.id and
          is_nil(s.cancelled_at) and s.starts_at >= ^left and s.starts_at < ^right,
      select:
        {s.id, s.starts_at, type(coalesce(o.seats, 0), :integer),
         coalesce(s.attendance_capacity, s.capacity)}
    )
    |> services(f, b.organization_id)
    |> Repo.all()
    |> Enum.map(fn {id, at, seats, capacity} ->
      row(id, at, "occupied", "seats", seats, capacity)
    end)
  end

  defp facts(n, _, b, left, right, f) do
    Reports.cohort(b, left, right)
    |> Reports.attended()
    |> services(f, b.organization_id)
    |> select([v], {v.id, v.starts_at, v.price_minor, v.currency, v.terms, v.seats})
    |> Repo.all()
    |> Enum.map(fn {id, at, price, currency, terms, seats} ->
      case n do
        3 ->
          row(id, at, "visits", "visits", 1)

        48 ->
          row(
            id,
            at,
            "discount",
            currency,
            case get_in(terms, ["discount", "base_minor"]) do
              nil -> 0
              base -> max(0, base * seats - price)
            end
          )

        2 ->
          row(id, at, "delivered", currency, price)
      end
    end)
  end

  # Local hour boundaries can be missing or repeated on a DST transition.
  @doc false
  def hour_slices(day, b, a, z) do
    boundaries =
      for hour <- 0..23,
          instant <- Ritmica.Scheduling.Calendar.local_times(day, Time.new!(hour, 0, 0), b),
          do: DateTime.to_unix(instant, :microsecond)

    for [left, right] <-
          [a, z | boundaries]
          |> Enum.filter(&(&1 >= a and &1 <= z))
          |> Enum.uniq()
          |> Enum.sort()
          |> Enum.chunk_every(2, 1, :discard),
        at = DateTime.from_unix!(left, :microsecond),
        do: {DateTime.shift_zone!(at, b.time_zone).hour, at, left, right}
  end

  defp services(q, filters, org) do
    q = if ids = filters["service_ids"], do: where(q, [v], v.service_id in ^ids), else: q

    if cats = filters["category_ids"] do
      ids =
        from(s in Service,
          where: s.organization_id == ^org and s.category_id in ^cats,
          select: s.id
        )

      where(q, [v], v.service_id in subquery(ids))
    else
      q
    end
  end

  @doc false
  def row(id, at, series, unit, value, denominator \\ nil),
    do: %{id: id, at: at, series: series, unit: unit, value: value, denominator: denominator}
end
