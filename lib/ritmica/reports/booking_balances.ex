defmodule Ritmica.Reports.BookingBalances do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Repo, Reports}
  alias Ritmica.Payments.{Attempt, CertificateEntry, Share, Visit}
  alias Ritmica.Reports.CardQuery

  def read(cohort, number, now) do
    ids = from(b in cohort, select: b.id)

    charges =
      from(s in Share,
        join: a in Attempt,
        on: a.organization_id == s.organization_id and a.id == s.attempt_id,
        where: s.booking_id in subquery(ids) and s.active and a.status == :succeeded,
        group_by: s.booking_id,
        select: %{id: s.booking_id, value: type(sum(s.amount_minor), :integer)}
      )

    links =
      from(s in Share,
        join: a in Attempt,
        on: a.id == s.attempt_id and a.organization_id == s.organization_id,
        where:
          s.booking_id in subquery(ids) and s.active and a.status == :pending and a.kind == :link,
        group_by: s.booking_id,
        select: %{id: s.booking_id, value: type(sum(s.amount_minor), :integer)}
      )

    credits =
      from(e in CertificateEntry,
        where: e.booking_id in subquery(ids),
        group_by: e.booking_id,
        select: %{id: e.booking_id, value: type(0 - sum(e.delta_minor), :integer)}
      )

    rows =
      from(b in Reports.counted(cohort),
        left_join: c in subquery(charges),
        on: c.id == b.id,
        left_join: link in subquery(links),
        on: link.id == b.id,
        left_join: e in subquery(credits),
        on: e.id == b.id,
        left_join: v in Visit,
        on: v.booking_id == b.id and v.organization_id == b.organization_id,
        select:
          {b.id, b.starts_at, b.ends_at, b.status, b.attendance, b.price_minor, b.currency,
           coalesce(c.value, 0), coalesce(e.value, 0), v.status, coalesce(link.value, 0)}
      )
      |> Repo.all()

    losses = if number == 15, do: cancellation_losses(cohort), else: %{}

    balances =
      Enum.flat_map(rows, fn {id, at, finish, status, attendance, price, unit, cash, credit, pass,
                              pending} ->
        payable = if pass in [:reserved, :spent], do: 0, else: max(price - cash - credit, 0)

        cond do
          number == 14 and status == :confirmed and DateTime.after?(at, now) and
              DateTime.diff(at, now, :day) < 90 ->
            [
              CardQuery.row(id, at, "paid", unit, cash),
              CardQuery.row(id, at, "certificate", unit, credit),
              CardQuery.row(id, at, "pending_link", unit, min(payable, pending)),
              CardQuery.row(id, at, "expected", unit, max(0, payable - pending))
            ]

          number == 55 and status in [:confirmed, :completed] and payable > 0 ->
            [
              CardQuery.row(
                id,
                at,
                if(DateTime.after?(at, now), do: "future", else: "past"),
                unit,
                payable
              )
            ]

          number == 15 and status == :cancelled ->
            [
              CardQuery.row(id, at, "cancelled", "minutes", DateTime.diff(finish, at, :minute))
              | Map.get(losses, id, [])
            ]

          number == 15 and (attendance == :arrived or status == :no_show) ->
            group = if status == :no_show, do: "no_show", else: "attended"

            details =
              if payable > 0,
                do: [
                  CardQuery.row(id, at, "#{group}_unpaid", unit, payable),
                  CardQuery.row(
                    id,
                    at,
                    "#{group}_unpaid",
                    "minutes",
                    DateTime.diff(finish, at, :minute)
                  )
                ],
                else: []

            if status == :no_show,
              do: [CardQuery.row(id, at, group, "visits", 1) | details],
              else: details

          true ->
            []
        end
      end)

    if number == 15, do: balances ++ group_changes(cohort), else: balances
  end

  defp group_changes(cohort) do
    alias Ritmica.Scheduling.{Booking, Event, Session}

    cancellations =
      from(v in Reports.counted(cohort),
        join: e in Event,
        on:
          e.organization_id == v.organization_id and e.booking_id == v.id and e.kind == :cancelled,
        where: not is_nil(v.session_id) and v.status == :cancelled,
        group_by: [v.organization_id, v.session_id],
        select: %{
          org: v.organization_id,
          session: v.session_id,
          first: min(e.inserted_at),
          count: count(v.id, :distinct)
        }
      )

    from(v in Reports.counted(Booking),
      join: c in subquery(cancellations),
      on: c.org == v.organization_id and c.session == v.session_id,
      join: s in Session,
      on: s.id == v.session_id and s.organization_id == v.organization_id,
      where: is_nil(s.cancelled_at),
      group_by: [s.id, s.starts_at, s.attendance_capacity, s.capacity, c.count, c.first],
      select:
        {s.id, s.starts_at, c.count,
         filter(count(v.id), v.inserted_at > c.first and is_nil(v.rescheduled_from_id)),
         type(
           coalesce(filter(sum(v.seats), v.status in [:confirmed, :completed, :no_show]), 0),
           :integer
         ), coalesce(s.attendance_capacity, s.capacity)}
    )
    |> Repo.all()
    |> Enum.flat_map(fn {id, at, cancelled, new, occupied, capacity} ->
      [
        CardQuery.row(id, at, "group_cancelled", "bookings", cancelled),
        CardQuery.row(id, at, "group_new_after_cancellation", "bookings", new),
        CardQuery.row(id, at, "group_occupied", "seats", occupied, capacity)
      ]
    end)
  end

  defp cancellation_losses(cohort) do
    alias Ritmica.Scheduling.{Booking, Event}
    cancelled = from(v in Reports.counted(cohort), where: v.status == :cancelled)
    refunds = Ritmica.Reports.Finance.by_visit(cancelled, :booking)

    changes =
      from(e in Event,
        where: e.kind == :cancelled,
        group_by: [e.organization_id, e.booking_id],
        select: %{id: e.booking_id, org: e.organization_id, time: max(e.inserted_at)}
      )

    rows =
      Repo.all(
        from(v in cancelled,
          join: e in subquery(changes),
          on: e.id == v.id and e.org == v.organization_id,
          left_join: sale in Booking,
          on:
            is_nil(v.session_id) and sale.organization_id == v.organization_id and
              sale.branch_id == v.branch_id and sale.performer_id == v.performer_id and
              sale.id != v.id and is_nil(sale.session_id) and
              sale.status in [:confirmed, :completed, :no_show] and not sale.payment_hold and
              sale.inserted_at >= e.time and sale.starts_at < v.ends_at and
              sale.ends_at > v.starts_at,
          select:
            {{v.id, v.starts_at, v.ends_at, v.session_id, v.price_minor, v.currency, e.time},
             {sale.id, sale.starts_at, sale.ends_at}}
        )
      )

    rows
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {{id, start, finish, session, price, currency, cancelled_at}, sales} ->
      lead = max(0, DateTime.diff(start, cancelled_at, :minute))
      timing = CardQuery.row(id, start, "cancel_notice", "minutes", lead)

      if session do
        {id, [timing]}
      else
        left = DateTime.to_unix(start, :second)
        right = DateTime.to_unix(finish, :second)

        clips =
          for {key, a, b} <- sales,
              key,
              do:
                {max(left, DateTime.to_unix(a, :second)),
                 min(right, DateTime.to_unix(b, :second))}

        {_, resold} =
          clips
          |> Enum.sort()
          |> Enum.reduce({left, 0}, fn {a, b}, {last, total} ->
            {max(last, b), total + max(0, b - max(a, last))}
          end)

        unused = max(0, right - left - resold)
        retained = get_in(refunds, [id, currency, :net_minor]) || 0
        amount = div(max(0, price - retained) * unused, max(1, right - left))

        {id,
         [
           timing,
           CardQuery.row(id, start, "not_rebooked", "seconds", unused),
           CardQuery.row(id, start, "estimated_loss", currency, amount)
         ]}
      end
    end)
  end
end
