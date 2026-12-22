defmodule Ritmica.Scheduling.BookingTransition do
  @moduledoc false

  import Ecto.Changeset
  import Ritmica.Scheduling.BookingAllocation, only: [valid_text?: 2]

  import Ritmica.Scheduling.BookingScope,
    only: [
      check_revision: 2,
      identity: 1,
      lock_booking: 3,
      lock_resources: 4,
      replay: 3,
      with_revision: 2
    ]

  alias Ritmica.{Access, Blocks, Certificates, Passes, Payments, Repo}
  alias Ritmica.Command
  alias Ritmica.Scheduling.{Booking, Calendar, Event, Occupancy, Projection, Scope}

  def cancel(actor, org, key, booking_id, reason),
    do: transition(actor, org, key, booking_id, :cancelled, reason)

  def cancel_on_customer_request(actor, org, key, booking_id, reason) do
    Access.run_locked(actor, org, :transition, "FOR SHARE", fn member ->
      transition_as(member, org, key, booking_id, :cancelled, reason, :customer)
    end)
  end

  def complete(actor, org, key, booking_id, reason),
    do: transition(actor, org, key, booking_id, :completed, reason)

  def no_show(actor, org, key, booking_id, reason),
    do: transition(actor, org, key, booking_id, :no_show, reason)

  def cancel_own({:customer, account_id} = scope, org, key, booking_id, reason)
      when is_integer(account_id) and is_integer(org) do
    Ritmica.OrganizationStorage.run(org, fn ->
      Ritmica.Audit.with_source(:customer, account_id, fn ->
        transition_as(scope, org, key, booking_id, :cancelled, reason)
      end)
    end)
  end

  def staff_transition(actor, org, key, booking_id, revision, status, reason, initiative)
      when is_integer(revision) and status in [:cancelled, :completed, :no_show] and
             initiative in [:studio, :customer] do
    Access.run_locked(actor, org, :transition, "FOR SHARE", fn member ->
      transition_as(member, org, key, booking_id, status, reason, initiative, revision)
    end)
  end

  defp transition(actor, org, key, booking_id, status, reason) do
    Access.run_locked(actor, org, :transition, "FOR SHARE", fn member ->
      transition_as(member, org, key, booking_id, status, reason)
    end)
  end

  defp transition_as(
         scope,
         org,
         key,
         booking_id,
         status,
         reason,
         initiative \\ nil,
         revision \\ nil
       )

  defp transition_as(scope, org, key, booking_id, status, reason, initiative, revision)
       when is_integer(booking_id) and is_binary(reason) do
    reason = String.trim(reason)
    initiative = initiative || if(match?({:customer, _}, scope), do: :customer, else: :studio)

    if valid_text?(reason, 255) and reason != "" do
      Command.run(
        org,
        Atom.to_string(status),
        key,
        with_revision(
          if(initiative == :customer and match?(%Access{}, scope),
            do: {identity(scope), booking_id, reason, initiative},
            else: {identity(scope), booking_id, reason}
          ),
          revision
        ),
        fn ->
          with {:ok, _} <- Access.found(Blocks.lock_organization(org, "FOR SHARE")),
               {:ok, booking} <- lock_booking(scope, org, booking_id),
               :ok <- check_revision(booking, revision),
               :ok <- transition_allowed(booking, status),
               {:ok, context} <- lock_resources(scope, org, [], booking),
               :ok <- can_transition(scope, booking, context, status),
               {:ok, span} <- change_status(booking, status, context),
               :ok <-
                 funding_transition(booking, status, initiative, elem(identity(scope), 1), reason),
               :ok <- Projection.invalidate_spans(List.wrap(span)),
               {:ok, _} <- Event.record(booking, identity(scope), status, reason) do
            if is_nil(span), do: Ritmica.Scheduling.JournalChanges.notify([booking], :status)
            {:ok, [booking.id]}
          end
        end,
        &replay(scope, org, &1)
      )
    else
      {:error, :invalid_reason}
    end
  end

  defp transition_as(_, _, _, _, _, _, _, _), do: {:error, :invalid_transition}

  defp transition_allowed(booking, _), do: confirm_active(booking)

  def funding_transition(booking, status, initiative, actor, reason) do
    with :ok <- Passes.transition(booking, status, initiative, actor),
         :ok <- Certificates.transition(booking, status, initiative, actor),
         do: Payments.transition(booking, status, initiative, actor, reason)
  end

  def confirm_active(%Booking{status: :confirmed, payment_hold: false}), do: :ok
  def confirm_active(_), do: {:error, :invalid_transition}

  def can_change(scope, original, context, action) do
    performer_id = current_performer(original, context)

    cond do
      not Scope.performer_allowed?(scope, performer_id) ->
        {:error, :not_found}

      match?({:customer, _}, scope) ->
        {cancel, reschedule} = customer_change_options(original, context.now)

        if (action == :cancel and cancel) or (action == :reschedule and reschedule),
          do: :ok,
          else: {:error, :deadline_passed}

      true ->
        :ok
    end
  end

  def customer_change_options(%Booking{status: :confirmed, payment_hold: false} = booking, now) do
    minutes = booking.terms["policy"]["cancellation_notice_minutes"]
    deadline = DateTime.add(booking.starts_at, -minutes, :minute)
    before_deadline = Calendar.before?(now, deadline)

    if before_deadline do
      {true, true}
    else
      pass = Passes.covered?(booking.id)

      funded =
        Payments.funded?(booking.id) or pass or
          Certificates.credit(booking.id) > 0

      can_move =
        funded and Calendar.before?(now, booking.starts_at) and
          not (booking.terms["conditional_path"] == true and pass)

      {funded, can_move}
    end
  end

  def customer_change_options(_, _), do: {false, false}

  defp can_transition(scope, booking, context, :cancelled),
    do: can_change(scope, booking, context, :cancel)

  defp can_transition(scope, booking, context, status) do
    limit = if status == :completed, do: booking.ends_at, else: booking.starts_at

    cond do
      not Scope.performer_allowed?(scope, current_performer(booking, context)) ->
        {:error, :not_found}

      Calendar.before?(context.now, limit) ->
        {:error, :too_early}

      true ->
        :ok
    end
  end

  defp current_performer(%Booking{session_id: nil, performer_id: performer_id}, _),
    do: performer_id

  defp current_performer(booking, context), do: context.sessions[booking.session_id].performer_id

  def change_status(booking, status, context) do
    with {:ok, _} <- booking |> change(status: status) |> Repo.update() do
      {:ok, released_span(booking, status, context)}
    end
  end

  def released_span(%Booking{occupancy_id: id}, status, _)
      when not is_nil(id) and status in [:cancelled, :no_show],
      do: Occupancy.release(id)

  def released_span(%Booking{session_id: id}, status, context)
      when status in [:cancelled, :no_show],
      do: Repo.get!(Occupancy, context.sessions[id].occupancy_id)

  def released_span(_, _, _), do: nil
end
