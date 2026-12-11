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
        left_join: e in subquery(credits),
        on: e.id == b.id,
        left_join: v in Visit,
        on: v.booking_id == b.id and v.organization_id == b.organization_id,
        select:
          {b.id, b.starts_at, b.ends_at, b.status, b.attendance, b.price_minor, b.currency,
           coalesce(c.value, 0), coalesce(e.value, 0), v.status}
      )
      |> Repo.all()

    Enum.flat_map(rows, fn {id, at, finish, status, attendance, price, unit, cash, credit, pass} ->
      payable = if pass in [:reserved, :spent], do: 0, else: max(price - cash - credit, 0)

      cond do
        number == 14 and status == :confirmed and DateTime.after?(at, now) and
            DateTime.diff(at, now, :day) < 90 ->
          [
            CardQuery.row(id, at, "paid", unit, cash),
            CardQuery.row(id, at, "expected", unit, payable)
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

        number == 15 and status in [:cancelled, :no_show] ->
          [
            CardQuery.row(
              id,
              at,
              to_string(status),
              "minutes",
              DateTime.diff(finish, at, :minute)
            )
          ]

        number == 15 and attendance == :arrived and payable > 0 ->
          [CardQuery.row(id, at, "unpaid", unit, payable)]

        true ->
          []
      end
    end)
  end
end
