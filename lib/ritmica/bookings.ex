defmodule Ritmica.Bookings do
  @moduledoc """
  Booking commands accept trusted staff account IDs or authenticated client scopes.
  Public callers select a published organization by slug and supply guest contact data.
  All successful commands return the immutable list of affected booking IDs.
  """

  alias Ritmica.Access

  alias Ritmica.Scheduling.{
    AttendanceCorrection,
    BookingCreation,
    BookingTransition,
    Reschedule,
    SeriesCommands
  }

  defdelegate book(actor, org, key, customer_id, requests), to: BookingCreation
  defdelegate book_with_pass(actor, org, key, customer_id, requests, pass_id), to: BookingCreation

  defdelegate book_for_customer_with_pass(scope, org, key, customer_id, requests, pass_id),
    to: BookingCreation

  defdelegate book_weekly(actor, org, key, customer_id, request, recurrence), to: BookingCreation
  defdelegate book_for_customer(scope, org, key, customer_id, requests), to: BookingCreation
  defdelegate public_book(slug, key, contact, requests), to: BookingCreation
  defdelegate book_published_guest(org, key, contact, requests), to: BookingCreation

  defdelegate public_for_account(account_id, org, key, contact, requests, pass_id \\ nil),
    to: BookingCreation

  def cancel_session(actor, org, _key, session_id, _reason) do
    Access.run(actor, org, :bulk, fn member ->
      with true <- Access.bulk_cancellation?(member),
           {:ok, _} <- SeriesCommands.note_target(member, :session, session_id) do
        {:error, :strong_confirmation_required}
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  @doc false
  def cancel_shift_item(row, item) do
    member = %Ritmica.Access{
      role: :owner,
      account_id: row.actor_id,
      organization_id: row.organization_id
    }

    Ritmica.ShiftCancellations.Item.cancel_shift_item(row, item, member)
  end

  defdelegate cancel(actor, org, key, booking_id, reason), to: BookingTransition

  defdelegate cancel_on_customer_request(actor, org, key, booking_id, reason),
    to: BookingTransition

  defdelegate complete(actor, org, key, booking_id, reason), to: BookingTransition
  defdelegate no_show(actor, org, key, booking_id, reason), to: BookingTransition

  defdelegate preview_correction(actor, org, id, revision, target), to: AttendanceCorrection

  defdelegate correct(actor, org, id, revision, target, reason, key, token),
    to: AttendanceCorrection

  defdelegate cancel_own(scope, org, key, booking_id, reason), to: BookingTransition

  defdelegate reschedule(actor, org, key, booking_id, request), to: Reschedule
  defdelegate staff_reschedule(actor, org, key, booking_id, revision, request), to: Reschedule

  defdelegate staff_transition(actor, org, key, booking_id, revision, status, reason, initiative),
    to: BookingTransition

  defdelegate reschedule_own(scope, org, key, booking_id, request), to: Reschedule

  defdelegate save_journal_entry(context, customer, key, request, series, revision, reservation),
    to: Ritmica.Scheduling.SaveJournalEntry,
    as: :run

  defdelegate create_visits(actor, org, key, customer, requests),
    to: Ritmica.Scheduling.BookingEditor,
    as: :create

  defdelegate update_visit(actor, org, key, id, revision, customer, request),
    to: Ritmica.Scheduling.BookingEditor,
    as: :update

  defdelegate booking_categories(actor, org),
    to: Ritmica.Scheduling.BookingEditor,
    as: :categories

  defdelegate create_booking_category(actor, org, name),
    to: Ritmica.Scheduling.BookingEditor,
    as: :create_category

  defdelegate cancel_reservation(actor, org, branch, id, key),
    to: Ritmica.Scheduling.BookingReservations,
    as: :cancel

  defdelegate reservation(actor, org, branch, id),
    to: Ritmica.Scheduling.BookingReservations,
    as: :get

  defdelegate reservations(actor, org, branch, day, days, filters),
    to: Ritmica.Scheduling.BookingReservations,
    as: :list

  defdelegate save_booking_template(actor, org, branch, form),
    to: Ritmica.Scheduling.BookingSeries,
    as: :save_template

  defdelegate booking_templates(actor, org, branch),
    to: Ritmica.Scheduling.BookingSeries,
    as: :templates

  defdelegate visit(actor, org, id), to: Ritmica.Scheduling.Visit, as: :get

  defdelegate change_comment(actor, org, id, revision, key, comment),
    to: Ritmica.Scheduling.Visit,
    as: :change_comment

  defdelegate undo_comment(actor, org, id, revision, key, previous_comment),
    to: Ritmica.Scheduling.Visit,
    as: :undo_comment

  defdelegate mark_attendance(actor, org, id, revision, key, attendance),
    to: Ritmica.Scheduling.Visit,
    as: :mark_attendance
end
