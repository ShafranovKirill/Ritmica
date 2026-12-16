defmodule Ritmica.Scheduling.AttendanceCorrection do
  @moduledoc false

  import Ecto.Changeset
  import Ritmica.Scheduling.BookingAllocation, only: [seat_available?: 3, valid_text?: 2]

  import Ritmica.Scheduling.BookingScope,
    only: [check_revision: 2, lock_booking: 3, lock_resources: 4]

  import Ritmica.Scheduling.BookingTransition, only: [released_span: 3]

  alias Ritmica.{Certificates, Passes, Payments, Repo, Scheduling}
  alias Ritmica.Payments.Refunds

  alias Ritmica.Scheduling.{
    Booking,
    Calendar,
    Command,
    Event,
    Occupancy,
    Projection,
    Scope,
    Session,
    Visit
  }

  def preview_correction(actor, org, id, revision, target)
      when is_integer(id) and is_integer(revision) and
             target in [:confirmed, :completed, :no_show] do
    correction_scope(actor, org, id, fn member, booking ->
      with :ok <- check_revision(booking, revision),
           {:ok, state} <- correction_state(member, booking, target) do
        token =
          Phoenix.Token.sign(
            RitmicaWeb.Endpoint,
            "visit correction",
            {actor, org, id, revision, target, correction_digest(state)}
          )

        {:ok,
         %{
           id: id,
           revision: revision,
           target: target,
           token: token,
           financial: correction_financial(state, booking, target),
           from: booking.status
         }}
      end
    end)
  end

  def preview_correction(_, _, _, _, _), do: {:error, :invalid_input}

  def correct(actor, org, id, revision, target, reason, key, token)
      when is_integer(id) and is_integer(revision) and is_binary(reason) and
             is_binary(token) and byte_size(token) <= 1_024 and
             target in [:confirmed, :completed, :no_show] do
    if valid_text?(reason, 255) and String.trim(reason) != "" do
      correction_scope(actor, org, id, fn member, booking ->
        with :ok <- correction_payment_permission(member, Refunds.correction_state(id)) do
          Command.run(
            org,
            "attendance_corrected",
            key,
            {actor, id, revision, target, reason, token},
            fn ->
              with :ok <- check_revision(booking, revision),
                   {:ok, state} <- correction_state(member, booking, target),
                   :ok <- verify_correction(token, actor, org, booking, target, state),
                   {:ok, result} <-
                     apply_correction(member, booking, target, state, String.trim(reason)) do
                {:ok, [result]}
              end
            end,
            &{:ok, {:replayed, &1}}
          )
        end
      end)
      |> case do
        {:ok, [result]} ->
          Phoenix.PubSub.broadcast(
            Ritmica.PubSub,
            Visit.topic(org, id),
            :visit_changed
          )

          {:ok, result}

        {:ok, {:replayed, [result]}} ->
          {:ok, result}

        error ->
          error
      end
    else
      {:error, :invalid_reason}
    end
  end

  def correct(_, _, _, _, _, _, _, _), do: {:error, :invalid_input}

  defp correction_scope(actor, org, id, fun) do
    Payments.managed(actor, org, :attendance, fn member ->
      with {:ok, booking} <- lock_booking(member, org, id), do: fun.(member, booking)
    end)
  end

  defp correction_state(member, booking, target) do
    with :ok <- correction_transition(booking, target),
         payment = Refunds.correction_state(booking.id),
         :ok <- correction_payment_permission(member, payment),
         true <- Refunds.correction_available?(payment) do
      {:ok,
       %{
         payment: payment,
         pass: Passes.correction_state(booking.id),
         certificates: Certificates.correction_state(booking.id)
       }}
    else
      false -> {:error, :reconciliation_required}
      error -> error
    end
  end

  defp correction_payment_permission(member, payment) do
    if is_nil(payment) or member.role == :owner or member.refund_payments,
      do: :ok,
      else: {:error, :forbidden}
  end

  defp correction_transition(%Booking{status: :completed}, :no_show), do: :ok

  defp correction_transition(%Booking{status: :no_show, ends_at: ends_at}, target)
       when target in [:confirmed, :completed] do
    next = if Calendar.before?(DateTime.utc_now(), ends_at), do: :confirmed, else: :completed
    if next == target, do: :ok, else: {:error, :command_unavailable}
  end

  defp correction_transition(_, _), do: {:error, :command_unavailable}

  defp verify_correction(token, actor, org, booking, target, state) do
    %{id: id, revision: revision} = booking

    with {:ok, {^actor, ^org, ^id, ^revision, ^target, digest}} <-
           Phoenix.Token.verify(RitmicaWeb.Endpoint, "visit correction", token, max_age: 600),
         true <- digest == correction_digest(state) do
      :ok
    else
      _ -> {:error, :stale_preview}
    end
  end

  defp correction_digest(state) do
    :crypto.hash(:sha256, :erlang.term_to_binary(state, [:deterministic]))
  end

  defp correction_financial(%{payment: nil}, _, _), do: nil

  defp correction_financial(%{payment: state}, booking, target) do
    refunded =
      for item <- state.refunds, item.status == :succeeded, reduce: 0 do
        total -> total + item.amount_minor
      end

    %{
      currency: booking.currency,
      allocated_minor: state.share.amount_minor,
      refunded_minor: refunded,
      available_refund_minor: state.remaining,
      suggested_refund_minor:
        if(target == :no_show,
          do:
            min(
              state.remaining,
              div(
                state.share.amount_minor *
                  Map.get(state.share.policy, "no_show_refund_percent", 0),
                100
              )
            ),
          else: 0
        ),
      discrepancy_minor: if(target != :no_show, do: refunded, else: 0)
    }
  end

  defp apply_correction(member, booking, target, state, reason) do
    actor = member.account_id

    with {:ok, context} <- lock_resources(member, member.organization_id, [], booking),
         :ok <- correction_transition(booking, target),
         {:ok, changes, spans} <- correction_slot(booking, target, context),
         {:ok, corrected} <- Repo.update(change(booking, changes)),
         :ok <- Passes.correct(state.pass, booking, target, actor),
         :ok <- Certificates.correct(state.certificates, booking, target, actor),
         :ok <- Refunds.correct(state.payment, corrected, target, actor, reason),
         :ok <- Projection.invalidate_spans(spans),
         {:ok, _} <-
           Event.record_edit(
             corrected,
             actor,
             :attendance_corrected,
             %{"from" => Atom.to_string(booking.status), "to" => Atom.to_string(target)},
             reason
           ) do
      {:ok,
       %{
         "id" => corrected.id,
         "revision" => corrected.revision,
         "status" => Atom.to_string(target)
       }}
    end
  end

  defp correction_slot(%Booking{session_id: id} = booking, :confirmed, context)
       when is_integer(id) do
    case context.sessions[id] do
      %Session{cancelled_at: nil} = session ->
        if not Ritmica.ShiftCancellations.session_closing?(id) and
             seat_available?(session, booking.customer_id, booking.seats) do
          {:ok, [status: :confirmed, attendance: :arrived],
           [Repo.get!(Occupancy, session.occupancy_id)]}
        else
          {:error, :unavailable}
        end

      _ ->
        {:error, :unavailable}
    end
  end

  defp correction_slot(booking, :confirmed, context) do
    branch = context.branches[booking.branch_id]
    previous = Repo.get!(Occupancy, booking.occupancy_id)
    span = {previous.starts_at, previous.ends_at}

    if previous.active, do: Occupancy.release(previous.id)

    with true <- Scope.assigned?(branch, booking.performer_id),
         true <-
           Scheduling.fits?(
             branch,
             booking.performer_id,
             span,
             booking.service_id,
             booking.starts_at
           ),
         {:ok, [row]} <-
           Ritmica.Spaces.Availability.check(
             branch.organization_id,
             [
               %{
                 branch_id: branch.id,
                 service_id: booking.service_id,
                 space_id: booking.space_id,
                 starts_at: previous.starts_at,
                 ends_at: previous.ends_at,
                 seats: booking.seats
               }
             ],
             lock: true,
             exclude_bookings: [booking.id]
           ),
         {:ok, occupancy} <- Occupancy.reserve(branch, booking.performer_id, span) do
      {:ok,
       [
         status: :confirmed,
         attendance: :arrived,
         occupancy_id: occupancy.id,
         space_id: row.space_id
       ], [occupancy]}
    else
      false -> {:error, :unavailable}
      error -> error
    end
  end

  defp correction_slot(booking, :no_show, context) do
    {:ok, [status: :no_show], List.wrap(released_span(booking, :no_show, context))}
  end

  defp correction_slot(_, :completed, _),
    do: {:ok, [status: :completed, attendance: :arrived], []}
end
