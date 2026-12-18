defmodule Ritmica.Reports.BookingBalances do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Payments.{Attempt, CertificateEntry, Share, Visit}
  alias Ritmica.Reports.CardRows
  alias Ritmica.Scheduling.AttendanceFacts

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
      from(b in Ritmica.VisitFacts.counted(cohort),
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
              CardRows.row(id, at, "paid", unit, cash),
              CardRows.row(id, at, "certificate", unit, credit),
              CardRows.row(id, at, "pending_link", unit, min(payable, pending)),
              CardRows.row(id, at, "expected", unit, max(0, payable - pending))
            ]

          number == 55 and status in [:confirmed, :completed] and payable > 0 ->
            [
              CardRows.row(
                id,
                at,
                if(DateTime.after?(at, now), do: "future", else: "past"),
                unit,
                payable
              )
            ]

          number == 15 and status == :cancelled ->
            [
              CardRows.row(id, at, "cancelled", "minutes", DateTime.diff(finish, at, :minute))
              | Map.get(losses, id, [])
            ]

          number == 15 and (attendance == :arrived or status == :no_show) ->
            group = if status == :no_show, do: "no_show", else: "attended"

            details =
              if payable > 0,
                do: [
                  CardRows.row(id, at, "#{group}_unpaid", unit, payable),
                  CardRows.row(
                    id,
                    at,
                    "#{group}_unpaid",
                    "minutes",
                    DateTime.diff(finish, at, :minute)
                  )
                ],
                else: []

            if status == :no_show,
              do: [CardRows.row(id, at, group, "visits", 1) | details],
              else: details

          true ->
            []
        end
      end)

    if number == 15, do: balances ++ group_changes(cohort), else: balances
  end

  defp group_changes(cohort) do
    AttendanceFacts.group_changes(cohort)
    |> Enum.flat_map(fn {id, at, cancelled, new, occupied, capacity} ->
      [
        CardRows.row(id, at, "group_cancelled", "bookings", cancelled),
        CardRows.row(id, at, "group_new_after_cancellation", "bookings", new),
        CardRows.row(id, at, "group_occupied", "seats", occupied, capacity)
      ]
    end)
  end

  defp cancellation_losses(cohort) do
    cancelled = from(v in Ritmica.VisitFacts.counted(cohort), where: v.status == :cancelled)
    refunds = Ritmica.Reports.Finance.by_visit(cancelled, :booking)

    rows = AttendanceFacts.replacement_sales(cancelled)

    rows
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {{id, start, finish, session, price, currency, cancelled_at}, sales} ->
      lead = max(0, DateTime.diff(start, cancelled_at, :minute))
      timing = CardRows.row(id, start, "cancel_notice", "minutes", lead)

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
           CardRows.row(id, start, "not_rebooked", "seconds", unused),
           CardRows.row(id, start, "estimated_loss", currency, amount)
         ]}
      end
    end)
  end
end
