defmodule Ritmica.Reports.Advertising do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Blocks, Repo, Reports}
  alias Ritmica.Analytics.{Attribution, Connection, Cost, Import}
  alias Ritmica.Payments.Queries
  alias Ritmica.Reports.CardQuery
  alias Ritmica.LocalTime, as: Calendar
  alias Ritmica.Scheduling.Booking

  def read(member, branches, days, n) do
    org = member.organization_id
    connection = Repo.get_by(Connection, organization_id: org, active: true)

    cond do
      is_nil(connection) or not Blocks.enabled?(org, :advertising) ->
        empty(:source_disabled)

      true ->
        report(member, branches, days, n, connection)
    end
  end

  defp empty(state), do: %{state: state, rows: [], totals: []}

  defp report(member, branches, days, n, c) do
    zones = Map.new(branches, &{&1.id, &1.time_zone})
    ids = Map.keys(zones)

    all_branches =
      MapSet.new(Repo.all(from(b in Access.branches(member), select: b.id))) == MapSet.new(ids)

    allowed_spend = all_branches and member.role == :owner

    covered =
      if allowed_spend do
        ranges =
          Repo.all(
            from(i in Import,
              where:
                i.organization_id == ^c.organization_id and i.connection_id == ^c.id and
                  i.status == :complete and i.starts_on <= ^days.last and i.ends_on >= ^days.first,
              select: {i.starts_on, i.ends_on}
            )
          )

        Enum.count(days, fn day ->
          Enum.any?(ranges, fn {l, r} ->
            Date.compare(l, day) != :gt and Date.compare(day, r) != :gt
          end)
        end)
      else
        0
      end

    coverage =
      cond do
        not allowed_spend -> :organization_only
        covered == Enum.count(days) -> :complete
        covered == 0 -> :not_imported
        true -> :partial
      end

    costs =
      if n in [21, 23] and allowed_spend do
        for cost <-
              Repo.all(
                from(p in Cost,
                  where:
                    p.organization_id == ^c.organization_id and p.connection_id == ^c.id and
                      p.day >= ^days.first and p.day <= ^days.last,
                  order_by: [p.day, p.id]
                )
              ),
            {at, _} = Calendar.bounds(cost.day, c),
            do:
              Map.put(
                CardQuery.row(cost.id, at, "direct_spend", c.currency, cost.amount_minor),
                :branch_id,
                nil
              )
      else
        []
      end

    rows =
      if n == 22 do
        funnel(c, ids, zones, days)
      else
        clients(c, member, ids, zones, days, n) ++ costs
      end

    totals =
      for t <- CardQuery.totals(rows) do
        if (n in [21, 24] and t.denominator) && t.denominator < 15,
          do: Map.put(t, :comparison_note, "Мало данных для сравнения"),
          else: t
      end

    metrics =
      if n == 21 and coverage == :complete do
        spend = Enum.sum_by(costs, & &1.value)
        direct = Enum.filter(rows, &String.starts_with?(&1.series, "yandex/"))
        acquired = Enum.count(direct, &(&1.series == "yandex/new"))

        cac =
          if acquired > 0,
            do: [
              %{
                series: "account_spend_per_marked_new_customer",
                unit: c.currency,
                value: spend,
                denominator: acquired
              }
            ],
            else: []

        romi =
          for window <- [30, 90],
              spend > 0,
              Date.diff(Calendar.local_date(DateTime.utc_now(), c), days.last) > window do
            cash =
              direct
              |> Enum.filter(&(&1.series == "yandex/cash_#{window}d" and &1.unit == c.currency))
              |> Enum.sum_by(& &1.value)

            %{
              series: "marked_cash_vs_account_spend_#{window}d",
              unit: "ratio",
              value: cash - spend,
              denominator: spend
            }
          end

        cac ++ romi
      else
        []
      end

    buckets =
      if n == 23 do
        rows
        |> Enum.group_by(fn row ->
          Calendar.local_date(row.at, %{time_zone: Map.get(zones, row.branch_id, c.time_zone)})
        end)
        |> Enum.sort()
        |> Enum.map(fn {day, items} -> %{day: day, totals: CardQuery.totals(items)} end)
      else
        []
      end

    %{
      rows: rows,
      totals: totals ++ metrics,
      buckets: buckets,
      state: if(rows == [], do: :no_history, else: :available),
      spend_coverage: coverage,
      spend_scope: :direct_account,
      spend_time_zone: c.time_zone,
      include_vat: c.include_vat,
      attribution_model: c.model,
      imported_days: covered,
      external_steps: if(n == 22, do: %{impressions: :source_required, clicks: :source_required}),
      source: :booking_website
    }
  end

  # Determine first attendance before looking up its attribution. A tagged later
  # booking must never turn an existing customer into a newly acquired customer.
  defp clients(c, member, ids, zones, days, n) do
    now = DateTime.utc_now()
    earliest = DateTime.new!(Date.add(days.first, -1), ~T[00:00:00], "Etc/UTC")
    latest = DateTime.new!(Date.add(days.last, 2), ~T[00:00:00], "Etc/UTC")

    visits =
      from(v in Reports.attended(Booking),
        where:
          v.organization_id == ^c.organization_id and v.branch_id in ^ids and v.starts_at <= ^now
      )

    first =
      from(v in visits,
        join: person in Ritmica.Customers.Customer,
        on: person.id == v.customer_id and person.organization_id == v.organization_id,
        distinct: person.person_id,
        order_by: [person.person_id, v.starts_at, v.id],
        select: %{id: v.id, client: person.person_id, at: v.starts_at, branch: v.branch_id}
      )

    candidates = Repo.all(from(v in subquery(first), where: v.at >= ^earliest and v.at < ^latest))

    cohort =
      for v <- candidates,
          day = Calendar.local_date(v.at, %{time_zone: zones[v.branch]}),
          day in days,
          do: {v.client, v.id, v.at, v.branch, day}

    bookings = Enum.map(cohort, &elem(&1, 1))

    marked =
      Repo.all(
        from(a in Attribution,
          join: v in Booking,
          on: v.id == a.booking_id and v.organization_id == a.organization_id,
          where:
            a.organization_id == ^c.organization_id and a.connection_id == ^c.id and
              a.booking_id in ^bookings and v.source in [:customer, :guest],
          select: {a.booking_id, a.tags, a.yclid, a.campaign_ref}
        )
      )
      |> Map.new(fn {id, t, y, r} -> {id, channel(t, y, r)} end)

    customers = Enum.map(cohort, &elem(&1, 0))

    finish = DateTime.add(latest, if(n == 23, do: 0, else: 90), :day)

    returns =
      if n == 24 do
        Repo.all(
          from(v in visits,
            join: person in Ritmica.Customers.Customer,
            on: person.id == v.customer_id and person.organization_id == v.organization_id,
            where:
              person.person_id in ^customers and v.starts_at >= ^earliest and
                v.starts_at < ^finish,
            select: {person.person_id, v.id, v.starts_at, v.branch_id}
          )
        )
        |> Enum.group_by(&elem(&1, 0))
      else
        %{}
      end

    cash =
      Repo.all(
        from([e, a, cust] in Queries.scoped_cash_entries(member),
          where:
            cust.person_id in ^customers and cust.branch_id in ^ids and e.inserted_at >= ^earliest and
              e.inserted_at < ^finish and
              fragment("coalesce(?->>'product','') <> 'certificate'", a.package_terms),
          select:
            {cust.person_id, e.id, e.inserted_at, e.currency, e.kind, e.amount_minor,
             cust.branch_id}
        )
      )
      |> Enum.group_by(&elem(&1, 0))

    Enum.flat_map(cohort, fn {id, booking, at, b, day} ->
      case marked[booking] do
        nil ->
          []

        source ->
          entries =
            Enum.filter(cash[id] || [], fn {_, _, time, _, _, _, _} ->
              not DateTime.before?(time, at)
            end)

          people =
            Map.put(CardQuery.row(booking, at, "#{source}/new", "customers", 1), :branch_id, b)

          cond do
            n == 23 ->
              for {_, key, time, cur, kind, amount, branch} <- entries,
                  Calendar.local_date(time, %{time_zone: zones[branch]}) in days,
                  do:
                    Map.put(
                      CardQuery.row(
                        key,
                        time,
                        "#{source}/cash",
                        cur,
                        if(kind == :refund, do: -amount, else: amount)
                      ),
                      :branch_id,
                      branch
                    )

            true ->
              mature =
                for window <- [30, 90],
                    Date.diff(
                      Calendar.local_date(DateTime.utc_now(), %{time_zone: zones[b]}),
                      day
                    ) > window,
                    do:
                      cohort_rows(
                        n,
                        source,
                        window,
                        entries,
                        returns[id] || [],
                        booking,
                        at,
                        b,
                        day,
                        zones,
                        c.currency
                      )

              [people | List.flatten(mature)]
          end
      end
    end)
  end

  defp cohort_rows(n, source, window, entries, rest, booking, at, b, day, zones, currency) do
    elapsed = fn time -> Date.diff(Calendar.local_date(time, %{time_zone: zones[b]}), day) end
    returned = Enum.any?(rest, fn {_, _, time, _} -> elapsed.(time) in 1..window end)

    money =
      Enum.reduce(entries, %{currency => 0}, fn {_, _, time, cur, kind, amount, _}, acc ->
        if elapsed.(time) in 0..window do
          delta = if kind == :refund, do: -amount, else: amount
          Map.update(acc, cur, delta, &(&1 + delta))
        else
          acc
        end
      end)

    payments =
      for {cur, value} <- money,
          do:
            Map.put(
              CardQuery.row(booking, at, "#{source}/cash_#{window}d", cur, value, 1),
              :branch_id,
              b
            )

    if n == 24,
      do: [
        Map.put(
          CardQuery.row(
            booking,
            at,
            "#{source}/return_#{window}d",
            "customers",
            if(returned, do: 1, else: 0),
            1
          ),
          :branch_id,
          b
        )
        | payments
      ],
      else: payments
  end

  defp funnel(c, ids, zones, days) do
    bookings =
      Repo.all(
        from(a in Attribution,
          join: v in subquery(Reports.counted(Booking)),
          on: v.id == a.booking_id and v.organization_id == a.organization_id,
          join: person in Ritmica.Customers.Customer,
          on: person.id == v.customer_id and person.organization_id == v.organization_id,
          join: root in Booking,
          on: root.id == a.origin_booking_id and root.organization_id == a.organization_id,
          where:
            a.connection_id == ^c.id and a.organization_id == ^c.organization_id and
              v.branch_id in ^ids and root.branch_id in ^ids and
              root.source in [:guest, :customer],
          select:
            {person.person_id, v.id, root.inserted_at, v.branch_id, root.branch_id, v.attendance,
             v.status, a.tags, a.yclid, a.campaign_ref}
        )
      )

    rows =
      for {client, key, at, b, origin, att, status, t, y, r} <- bookings,
          Calendar.local_date(at, %{time_zone: zones[origin]}) in days,
          source = channel(t, y, r),
          source != nil,
          step <-
            if(att == :arrived and status in [:confirmed, :completed],
              do: ["booked", "attended"],
              else: ["booked"]
            ),
          do:
            {client,
             Map.put(CardQuery.row(key, at, "#{source}/#{step}", "customers", 1), :branch_id, b)}

    rows
    |> Enum.sort_by(fn {_, row} -> {row.at, row.id} end)
    |> Enum.uniq_by(fn {client, row} -> {client, row.series} end)
    |> Enum.map(&elem(&1, 1))
  end

  defp channel(tags, yclid, campaign) do
    case tags["utm_source"] do
      nil ->
        if yclid, do: "yandex", else: if(campaign, do: "marked_campaign")

      source ->
        if String.downcase(source) in ["yandex", "ya", "yandex_direct"],
          do: "yandex",
          else: source
    end
  end
end
