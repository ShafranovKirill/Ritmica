defmodule Ritmica.JournalPaymentFilterTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, Certificates, Organizations, Passes, Payments, Repo}
  alias Ritmica.Payments.{Attempt, Share}
  alias Ritmica.Scheduling.Journal

  setup do
    s = studio("payment-filter")
    trainer = performer(s)
    shift(s, trainer)

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :passes_and_gift_cards])

    %{s: s, trainer: trainer}
  end

  test "classifies only current payment allocations and keeps list and pages consistent", %{
    s: s,
    trainer: trainer
  } do
    unpaid = book(s, trainer, ~T[10:00:00])
    paid = book(s, trainer, ~T[11:00:00])
    pending = book(s, trainer, ~T[12:00:00])
    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "cash", [paid], :cash)
    # A previous allocation is retained when a payment is moved or released.
    old_attempt = Repo.one!(Attempt)

    Repo.insert!(%Share{
      organization_id: s.org.id,
      booking_id: pending,
      attempt_id: old_attempt.id,
      amount_minor: 150_000,
      policy: %{},
      active: false
    })

    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "pending-test", [pending], :cash)
    share = Repo.get_by!(Share, booking_id: pending, active: true)
    attempt = Repo.get!(Attempt, share.attempt_id)
    Repo.update!(Ecto.Changeset.change(attempt, status: :review))

    assert [^unpaid] = ids(s, :unpaid)
    assert [^paid] = ids(s, :paid)
    assert [^pending] = ids(s, :pending)

    assert {:ok, %{rows: [%{booking: %{id: ^paid}}], next: nil}} =
             Journal.page(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.day,
               %{payment_status: :paid},
               1,
               nil
             )

    {:ok, _} = Bookings.cancel(s.owner.id, s.org.id, "cancel-unpaid", unpaid, "studio")
    assert [] == ids(s, :unpaid)
  end

  test "treats a fully covered visit as paid and a partial certificate as outstanding", %{
    s: s,
    trainer: trainer
  } do
    full = book(s, trainer, ~T[10:00:00])
    partial = book(s, trainer, ~T[11:00:00])

    {:ok, card} =
      Certificates.issue(s.owner.id, s.org.id, "issue", s.customer.id, 200_000, "RUB", %{
        expires_on: s.day,
        partial: true,
        combine: true
      })

    {:ok, _} = Certificates.redeem(s.owner.id, s.org.id, "redeem-full", card.id, full, 150_000)
    {:ok, _} = Certificates.redeem(s.owner.id, s.org.id, "redeem-part", card.id, partial, 50_000)
    {:ok, pass} = Passes.issue(s.owner.id, s.org.id, "issue-pass", s.customer.id, %{visits: 1})

    {:ok, [pass_visit]} =
      Bookings.book_with_pass(
        s.owner.id,
        s.org.id,
        "pass-visit",
        s.customer.id,
        [selection(s, moment(s, ~T[12:00:00]), trainer)],
        pass.id
      )

    offer(s, trainer, s.branch, %{price_minor: 0, public: true})
    free = book(s, trainer, ~T[13:00:00])
    assert [^partial] = ids(s, :unpaid)
    assert [^full, ^pass_visit, ^free] = ids(s, :paid)
    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "cash-remainder", [partial], :cash)
    assert [^full, ^partial, ^pass_visit, ^free] = ids(s, :paid)
  end

  test "requires an enabled payment block and financial access within the requested branch", %{
    s: s
  } do
    other_branch = add_branch(s)
    admin = account("Administrator")
    member = grant(s.owner, s.org, admin, :admin, [s.branch])
    refute Journal.payment_filter_available?(admin.id, s.org.id)
    assert {:ok, []} = Journal.list(admin.id, s.org.id, s.branch.id, s.day, :day)

    assert {:error, :forbidden} =
             Journal.list(admin.id, s.org.id, s.branch.id, s.day, :day, %{payment_status: :paid})

    {:ok, _} = Payments.set_refund_access(s.owner.id, s.org.id, member.id, true)
    assert Journal.payment_filter_available?(admin.id, s.org.id)

    assert {:ok, []} =
             Journal.list(admin.id, s.org.id, s.branch.id, s.day, :day, %{payment_status: :unpaid})

    assert {:error, :not_found} =
             Journal.list(admin.id, s.org.id, other_branch.id, s.day, :day, %{
               payment_status: :paid
             })

    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [])
    refute Journal.payment_filter_available?(s.owner.id, s.org.id)

    assert {:error, :block_disabled} =
             Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day, %{
               payment_status: :unpaid
             })
  end

  defp book(s, trainer, time) do
    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, Time.to_iso8601(time), s.customer.id, [
        selection(s, moment(s, time), trainer)
      ])

    id
  end

  defp ids(s, status) do
    {:ok, rows} =
      Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day, %{payment_status: status})

    Enum.map(rows, & &1.booking.id)
  end
end
