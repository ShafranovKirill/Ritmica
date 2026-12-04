# Run with MIX_ENV=test against an empty, disposable rehearsal database.
import Ritmica.SchedulingFixtures
import Ritmica.TestFixtures, only: [add_branch: 1]

alias Ritmica.{Bookings, Organizations, Payments, Repo, Reports}
alias Ritmica.Payments.{Attempt, Refund, Refunds, YooKassa}
alias Ritmica.Scheduling.Booking

Application.put_env(:ritmica, :payment_adapters, %{"rehearsal" => YooKassa})

studio = studio("release-studio")
other = studio("release-other-studio")
trainer = performer(studio)
branch = add_branch(studio)
offer(studio, trainer, branch)
shift(studio, trainer)
shift(studio, trainer, %{}, branch)
public!(studio)

{:ok, _} =
  Organizations.set_blocks(studio.operator.id, studio.org.id, [
    :online_booking,
    :payments,
    :reports_and_payroll
  ])

{:ok, store} =
  Payments.register_store(studio.operator.id, studio.org.id, %{
    provider: "rehearsal",
    account_ref: "123",
    mode: :test,
    secret_ref: "RITMICA_PAYMENT_SECRET_REHEARSAL"
  })

{:ok, _} = Payments.set_store_active(studio.operator.id, studio.org.id, store.id, true)

{:ok, _} =
  Payments.set_prepaid(studio.owner.id, studio.org.id, studio.service.id, %{store_id: store.id})

individual = selection(studio, moment(studio, ~T[08:30:00]), trainer)

{:ok, [_]} =
  Bookings.book(studio.owner.id, studio.org.id, "individual", studio.customer.id, [individual])

{:error, {:unavailable, [_]}} =
  Bookings.book(studio.owner.id, studio.org.id, "cross-branch", studio.customer.id, [
    %{individual | branch_id: branch.id}
  ])

{:error, :forbidden} =
  Bookings.book(other.owner.id, studio.org.id, "other", studio.customer.id, [individual])

times = Enum.map([~T[10:00:00], ~T[12:00:00], ~T[14:00:00]], &moment(studio, &1))
%{sessions: sessions} = series(studio, trainer, times, 1)
requests = Enum.map(sessions, &%{branch_id: studio.branch.id, session_id: &1.id})
guest = %{name: "Rehearsal Guest", phone: "+79990000000"}
{:ok, checkout} = Bookings.public_book(studio.org.slug, "three", guest, requests)
{:ok, ^checkout} = Bookings.public_book(studio.org.slug, "three", guest, requests)
attempt = Repo.get_by!(Attempt, reference: checkout.payment_reference)

{:error, {:unavailable, [_]}} =
  Bookings.book(studio.owner.id, studio.org.id, "last-place", studio.customer.id, [hd(requests)])

external_id = "rehearsal-payment-#{attempt.id}"

payment = %{
  "id" => external_id,
  "status" => "succeeded",
  "test" => true,
  "amount" => YooKassa.amount(attempt.amount_minor, attempt.currency),
  "recipient" => %{"account_id" => store.account_ref},
  "metadata" => %{"ritmica_attempt" => attempt.reference}
}

{:ok, _} = Payments.settle(attempt, payment)
{:ok, _} = Payments.settle(attempt, payment)
[first, second, third] = Payments.shares(attempt)

{:ok, [_]} =
  Bookings.cancel(studio.owner.id, studio.org.id, "cancel-first", first.booking_id, "studio")

refund = Repo.get_by!(Refund, attempt_id: attempt.id, share_id: first.id)

refund_payload = %{
  "id" => "rehearsal-refund-#{refund.id}",
  "payment_id" => external_id,
  "status" => "succeeded",
  "amount" => YooKassa.amount(refund.amount_minor, attempt.currency),
  "metadata" => %{"ritmica_refund" => refund.reference}
}

attempt = Repo.reload!(attempt)
{:ok, _} = Refunds.settle(refund, attempt, refund_payload)
{:ok, _} = Refunds.settle(refund, attempt, refund_payload)

:cancelled = Repo.get!(Booking, first.booking_id).status
:confirmed = Repo.get!(Booking, second.booking_id).status
:confirmed = Repo.get!(Booking, third.booking_id).status

{:ok, report} =
  Reports.branch(studio.owner.id, studio.org.id, studio.branch.id, studio.day, studio.day)

%{"RUB" => %{charged_minor: 450_000, refunded_minor: 150_000, net_minor: 300_000}} =
  report.revenue

IO.inspect(%{
  slug: studio.org.slug,
  branch_id: studio.branch.id,
  service_id: studio.service.id,
  day: studio.day,
  report: report
})
