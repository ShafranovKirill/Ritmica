defmodule Ritmica.Scheduling.Reschedule do
  @moduledoc false

  import Ritmica.Scheduling.BookingAllocation, only: [create_all: 6, normalize_requests: 1]

  import Ritmica.Scheduling.BookingScope,
    only: [
      admission: 2,
      check_revision: 2,
      identity: 1,
      lock_booking: 3,
      lock_resources: 4,
      replay: 3,
      with_revision: 2
    ]

  import Ritmica.Scheduling.BookingTransition,
    only: [can_change: 4, change_status: 3, confirm_active: 1]

  alias Ritmica.{Access, Certificates, Passes, Repo}
  alias Ritmica.Payments.Refunds
  alias Ritmica.Scheduling.{Booking, Command, Event}

  def reschedule(actor, org, key, booking_id, request) do
    Access.run_locked(actor, org, :reschedule, "FOR SHARE", fn member ->
      reschedule_as(member, org, key, booking_id, request)
    end)
  end

  def staff_reschedule(actor, org, key, booking_id, revision, request)
      when is_integer(revision) do
    Access.run_locked(actor, org, :reschedule, "FOR SHARE", fn member ->
      reschedule_as(member, org, key, booking_id, request, revision)
    end)
  end

  def reschedule_own({:customer, account_id} = scope, org, key, booking_id, request)
      when is_integer(account_id) and is_integer(org) do
    Repo.transact(fn -> reschedule_as(scope, org, key, booking_id, request) end)
  end

  defp reschedule_as(scope, org, key, booking_id, request, revision \\ nil)

  defp reschedule_as(scope, org, key, booking_id, request, revision)
       when is_integer(booking_id) do
    with {:ok, [request]} <- normalize_requests([request]) do
      Command.run(
        org,
        "reschedule",
        key,
        with_revision({identity(scope), booking_id, request}, revision),
        fn ->
          with :ok <- admission(scope, org),
               {:ok, original} <- lock_booking(scope, org, booking_id),
               :ok <- check_revision(original, revision),
               :ok <- confirm_active(original),
               {:ok, request} <- preserve_seats(request, original),
               {:ok, context} <- lock_resources(scope, org, [request], original),
               :ok <- can_change(scope, original, context, :reschedule),
               {:ok, old_span} <- change_status(original, :cancelled, context),
               context =
                 Map.merge(context, %{
                   booking_form: original.terms["booking_form"],
                   booking_journey: original.terms["booking_journey"],
                   conditional_path: original.terms["conditional_path"]
                 }),
               {:ok, [id]} <-
                 create_all(scope, original.customer_id, [request], context, original.id, [
                   old_span
                 ]),
               replacement = Repo.get!(Booking, id),
               :ok <- Refunds.move(original, replacement),
               :ok <- Passes.move(original, replacement),
               :ok <- Certificates.move(original, replacement),
               {:ok, _} <-
                 Event.record(original, identity(scope), :rescheduled, "rescheduled", id) do
            {:ok, [id]}
          end
        end,
        fn ids ->
          with {:ok, _} <- replay(scope, org, [booking_id]), do: replay(scope, org, ids)
        end
      )
    end
  end

  defp reschedule_as(_, _, _, _, _, _), do: {:error, :not_found}

  defp preserve_seats(%{session_id: _} = request, %{seats: seats}) when seats > 1,
    do: {:ok, Map.put(request, :seats, seats)}

  defp preserve_seats(_, %{seats: seats}) when seats > 1, do: {:error, :invalid_selection}
  defp preserve_seats(request, _), do: {:ok, Map.delete(request, :seats)}
end
