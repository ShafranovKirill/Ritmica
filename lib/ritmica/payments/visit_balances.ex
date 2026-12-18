defmodule Ritmica.Payments.VisitBalances do
  @moduledoc "Batch settlement facts for visits, payroll and shift cancellation."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Payments.{Attempt, Balance, Certificate, CertificateEntry, Refund, Share, Visit}

  def visit_statuses,
    do: from(v in Visit, select: map(v, [:booking_id, :organization_id, :status]))

  def shift_allocations(ids) do
    pairs =
      Repo.all(
        from(s in Share,
          join: a in Attempt,
          on: a.id == s.attempt_id,
          where: s.active and s.booking_id in ^ids,
          select: {s.booking_id, {s, a}}
        )
      )
      |> Map.new()

    attempts = Enum.map(pairs, fn {_, {_, a}} -> a.id end)

    refunds =
      Repo.all(
        from(r in Refund,
          where: r.attempt_id in ^attempts and r.status != :canceled,
          group_by: [r.attempt_id, r.share_id],
          select: {r.attempt_id, r.share_id, type(sum(r.amount_minor), :integer)}
        )
      )

    totals = Enum.reduce(refunds, %{}, fn {a, _, n}, acc -> Map.update(acc, a, n, &(&1 + n)) end)
    reserved = Map.new(refunds, fn {_, s, n} -> {s, n} end)

    allocations =
      for id <- ids, {share, attempt} <- [pairs[id]] do
        available =
          min(
            share.amount_minor - Map.get(reserved, share.id, 0),
            attempt.amount_minor - Map.get(totals, attempt.id, 0)
          )

        {id, share, attempt, max(0, available)}
      end

    linked_ids =
      for {_, _, %{kind: :reserve, status: status, id: id}, _} <- allocations,
          status in [:pending, :review],
          do: id

    linked =
      Repo.all(
        from(s in Share,
          join: b in subquery(Ritmica.VisitFacts.bookings()),
          on: b.id == s.booking_id,
          where: s.active and s.attempt_id in ^linked_ids and b.payment_hold,
          select: {b.id, b.branch_id},
          order_by: b.id
        )
      )

    {allocations, linked}
  end

  def obligations(org, ids) do
    payments =
      Repo.all(
        from(s in Share,
          join: a in Attempt,
          on: a.id == s.attempt_id,
          left_join: r in Refund,
          on: r.share_id == s.id or (r.attempt_id == a.id and is_nil(r.share_id)),
          where: s.organization_id == ^org and s.booking_id in ^ids,
          order_by: [s.booking_id, s.id, r.id],
          select:
            {s.booking_id, s.amount_minor, a.currency, a.status, r.id, r.amount_minor, r.status}
        )
      )

    visits =
      Repo.all(
        from(v in Visit,
          where: v.organization_id == ^org and v.booking_id in ^ids,
          order_by: v.booking_id,
          select: {v.booking_id, v.status}
        )
      )

    certificates =
      Repo.all(
        from(e in CertificateEntry,
          join: c in Certificate,
          on: c.id == e.certificate_id and c.organization_id == e.organization_id,
          where: e.organization_id == ^org and e.booking_id in ^ids,
          group_by: [e.booking_id, e.certificate_id, c.currency],
          order_by: [e.booking_id, e.certificate_id],
          select: %{
            "booking_id" => e.booking_id,
            "currency" => c.currency,
            "credit_minor" => type(0 - sum(e.delta_minor), :integer),
            "restored_minor" =>
              type(
                coalesce(sum(e.delta_minor) |> filter(like(e.operation, "restore:%")), 0),
                :integer
              )
          }
        )
      )

    result = %{
      "payments" =>
        Enum.map(payments, fn {booking, amount, currency, status, refund, refund_amount,
                               refund_status} ->
          %{
            "booking_id" => booking,
            "amount_minor" => amount,
            "currency" => currency,
            "payment" => to_string(status),
            "refund_id" => refund,
            "refund_minor" => refund_amount,
            "refund" => refund_status && to_string(refund_status)
          }
        end),
      "visits" =>
        Enum.map(visits, fn {booking, status} ->
          %{"booking_id" => booking, "status" => to_string(status)}
        end)
    }

    if certificates == [], do: result, else: Map.put(result, "certificates", certificates)
  end

  def with_participant_payments(rows, money?, benefits?) do
    ids = Enum.map(rows, & &1.booking.id)
    pass_states = Balance.covering_pass_statuses()

    payments = payments(ids)

    passes =
      Repo.all(
        from(v in Visit,
          where: v.booking_id in ^ids and v.status in ^pass_states,
          select: {v.booking_id, v.status}
        )
      )
      |> Map.new()

    used_credit =
      from(e in CertificateEntry,
        where: e.booking_id in ^ids,
        group_by: [e.booking_id, e.certificate_id],
        having: sum(e.delta_minor) < 0,
        select: %{booking_id: e.booking_id, amount: 0 - sum(e.delta_minor)}
      )

    credits =
      Repo.all(
        from(e in subquery(used_credit),
          group_by: e.booking_id,
          select: {e.booking_id, type(sum(e.amount), :integer)}
        )
      )
      |> Map.new()

    Enum.map(rows, fn %{booking: booking} = row ->
      payment = payments[booking.id]
      pass = passes[booking.id]
      credit = Map.get(credits, booking.id, 0)

      Map.put(
        row,
        :payment,
        participant_payment(booking, payment, pass, credit, money?, benefits?)
      )
    end)
  end

  defp participant_payment(booking, payment, pass, credit, money?, benefits?) do
    {kind, status, paid, refund} =
      case payment do
        {share, kind, status, refunded} ->
          received = Balance.received(share, status)
          refund = min(received, refunded)
          {kind, status, received - refund, refund}

        nil ->
          {nil, nil, 0, 0}
      end

    actual_money? = paid > 0 || refund > 0 || status in [:pending, :review]

    methods =
      []
      |> then(&if(benefits? && pass, do: [:pass | &1], else: &1))
      |> then(&if(benefits? && credit > 0, do: [:certificate | &1], else: &1))
      |> then(
        &if(money? && actual_money? && kind in [:cash, :reserve, :link],
          do: [kind | &1],
          else: &1
        )
      )

    due = max(0, booking.price_minor - paid - credit)

    state =
      cond do
        booking.price_minor == 0 -> :free
        !money? && actual_money? -> nil
        !benefits? && (pass || credit > 0) -> nil
        refund > 0 && paid == 0 -> :refunded
        refund > 0 -> :refund_partial
        pass || due == 0 -> :paid
        paid > 0 || credit > 0 -> :partial
        status == :review -> :review
        booking.payment_hold || status == :pending -> :pending
        booking.status in Balance.payable_statuses() -> :unpaid
        true -> nil
      end

    if state || methods != [], do: %{state: state, methods: methods}
  end

  def payment_filter(query, status) do
    query = from(b in query, as: :journal_booking)

    shares =
      from(s in Share,
        join: a in Attempt,
        on: a.id == s.attempt_id and a.organization_id == s.organization_id,
        where: s.active and s.booking_id == parent_as(:journal_booking).id
      )

    received = from([_, a] in shares, where: a.status == :succeeded, select: 1)
    processing = from([_, a] in shares, where: a.status in [:pending, :review], select: 1)

    pass =
      from(v in Visit,
        where:
          v.booking_id == parent_as(:journal_booking).id and
            v.status in ^Balance.covering_pass_statuses(),
        select: 1
      )

    certificate =
      from(e in CertificateEntry,
        where: e.booking_id == parent_as(:journal_booking).id,
        having:
          sum(e.delta_minor) < 0 and
            0 - sum(e.delta_minor) >= parent_as(:journal_booking).price_minor,
        select: 1
      )

    covered =
      dynamic(
        [b],
        (b.status != :cancelled and b.price_minor == 0) or exists(subquery(received)) or
          exists(subquery(pass)) or exists(subquery(certificate))
      )

    pending = dynamic(exists(subquery(processing)))

    case status do
      :paid ->
        where(query, ^covered)

      :pending ->
        where(query, ^dynamic(not (^covered) and ^pending))

      :unpaid ->
        where(
          query,
          ^dynamic(
            [b],
            b.status in ^Balance.payable_statuses() and not (^covered) and not (^pending)
          )
        )
    end
  end

  def paid_minor(ids) do
    Enum.reduce(payments(ids), 0, fn {_, {share, _, status, refunded}}, total ->
      total + max(0, Balance.received(share, status) - refunded)
    end)
  end

  defp payments(ids) do
    Repo.all(
      from(s in Share,
        join: a in Attempt,
        on: a.id == s.attempt_id and a.organization_id == s.organization_id,
        left_join: r in Refund,
        on:
          r.attempt_id == a.id and r.organization_id == a.organization_id and
            r.status == :succeeded and (r.share_id == s.id or is_nil(r.share_id)),
        where: s.booking_id in ^ids and s.active,
        group_by: [s.id, a.id],
        select:
          {s.booking_id, {s, a.kind, a.status, type(coalesce(sum(r.amount_minor), 0), :integer)}}
      )
    )
    |> Map.new()
  end
end
