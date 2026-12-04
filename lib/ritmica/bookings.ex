defmodule Ritmica.Bookings do
  @moduledoc """
  Booking commands accept trusted staff account IDs or authenticated client scopes.
  Public callers select a published organization by slug and supply guest contact data.
  All successful commands return the immutable list of affected booking IDs.
  """
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{
    Access,
    Audit,
    Blocks,
    Certificates,
    Customers,
    Passes,
    Payments,
    Publication,
    Repo,
    Scheduling
  }

  alias Ritmica.Payments.Refunds
  alias Ritmica.Customers.Customer
  alias Ritmica.Identity.Membership

  alias Ritmica.Scheduling.{
    Booking,
    Calendar,
    Command,
    Event,
    Journal,
    Occupancy,
    Offers,
    Projection,
    Recurrence,
    Scope,
    Session
  }

  def book(actor, org, key, customer_id, requests) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      book_as(member, org, key, customer_id, requests)
    end)
  end

  def book_with_pass(actor, org, key, customer_id, requests, pass_id) when is_integer(pass_id) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      book_as(member, org, key, customer_id, requests, {:pass, pass_id})
    end)
  end

  def book_for_customer_with_pass(
        {:customer, actor} = scope,
        org,
        key,
        customer_id,
        requests,
        pass_id
      )
      when is_integer(actor) and is_integer(org) and is_integer(pass_id) do
    Repo.transact(fn -> book_as(scope, org, key, customer_id, requests, {:pass, pass_id}) end)
  end

  def book_weekly(actor, org, key, customer_id, %{branch_id: branch_id} = request, recurrence)
      when is_map(recurrence) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      payload = {identity(member), customer_id, request, recurrence}

      Command.run(
        org,
        "book_weekly",
        key,
        payload,
        fn ->
          with {:ok, branch} <- Scope.branch(member, org, branch_id),
               {:ok, starts} <- weekly_starts(branch, recurrence),
               {:ok, requests} <-
                 normalize_requests(Enum.map(starts, &Map.put(request, :starts_at, &1))) do
            execute_book(member, org, customer_id, requests)
          end
        end,
        &replay(member, org, &1)
      )
    end)
  end

  def book_for_customer({:customer, account_id} = scope, org, key, customer_id, requests)
      when is_integer(account_id) and is_integer(org) do
    Repo.transact(fn -> book_as(scope, org, key, customer_id, requests, :public_checkout) end)
  end

  def public_book(slug, key, contact, requests) when is_map(contact) do
    Repo.transact(fn ->
      with {:ok, org} <- Scope.public_organization(slug) do
        book_as(
          :guest,
          org.id,
          key,
          Map.take(contact, [:name, :phone]),
          requests,
          :public_checkout
        )
      end
    end)
  end

  @doc false
  def book_published_guest(org, key, contact, requests)
      when is_integer(org) and is_map(contact) do
    Repo.transact(fn -> book_as(:guest, org, key, contact, requests, :public_checkout) end)
  end

  @doc false
  def public_for_account(account_id, org, key, contact, requests, pass_id \\ nil)
      when is_integer(account_id) and is_map(contact) and (is_nil(pass_id) or is_integer(pass_id)) do
    funding = if pass_id, do: {:pass, pass_id}, else: :public_checkout

    Repo.transact(fn ->
      book_as({:customer, account_id}, org, key, {:contact, contact}, requests, funding)
    end)
  end

  def cancel_session(actor, org, _key, session_id, _reason) do
    Access.run(actor, org, :member, fn member ->
      with true <- Access.bulk_cancellation?(member),
           {:ok, _} <- Scheduling.note_target(member, :session, session_id) do
        {:error, :strong_confirmation_required}
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp cancel_session_bookings(_, %Session{cancelled_at: timestamp}, _)
       when not is_nil(timestamp),
       do: {:error, :invalid_transition}

  defp cancel_session_bookings(member, session, reason) do
    org = member.organization_id

    with {:ok, _} <- Scope.branch(member, org, session.branch_id),
         [session] <- Session.lock_many(org, [session.id]),
         {:ok, _} <- Repo.update(change(session, cancelled_at: DateTime.utc_now())),
         :ok <- Refunds.release_session_holds(org, session.id) do
      bookings =
        Repo.all(
          from(b in Booking,
            where:
              b.organization_id == ^org and b.session_id == ^session.id and b.status == :confirmed and
                not b.payment_hold,
            order_by: b.id,
            lock: "FOR NO KEY UPDATE"
          )
        )

      cancelled =
        Enum.reduce_while(bookings, {:ok, []}, fn booking, {:ok, ids} ->
          with {:ok, _} <- Repo.update(change(booking, status: :cancelled)),
               :ok <- funding_transition(booking, :cancelled, :studio, member.account_id, reason),
               {:ok, _} <- Event.record(booking, identity(member), :cancelled, reason) do
            {:cont, {:ok, [booking.id | ids]}}
          else
            error -> {:halt, error}
          end
        end)

      with {:ok, ids} <- cancelled,
           :ok <- Projection.invalidate_spans([Occupancy.release(session.occupancy_id)]),
           {:ok, _} <- Audit.record(member.account_id, org, "class_session.cancelled", session.id) do
        {:ok, Enum.reverse(ids)}
      end
    end
  end

  @doc false
  def cancel_shift_item(row, %{session_id: id}) when is_integer(id) do
    session =
      Repo.get_by!(Session,
        organization_id: row.organization_id,
        branch_id: row.branch_id,
        id: id
      )

    member = %Membership{
      role: :owner,
      account_id: row.actor_id,
      organization_id: row.organization_id
    }

    if session.cancelled_at do
      :ok
    else
      with {:ok, _} <- cancel_session_bookings(member, session, row.reason || "shift_cancelled"),
           do: :ok
    end
  end

  def cancel_shift_item(row, %{booking_id: id}) do
    booking =
      Repo.get_by!(Booking,
        organization_id: row.organization_id,
        branch_id: row.branch_id,
        id: id
      )

    case booking do
      %Booking{status: :confirmed, payment_hold: true} ->
        {_, attempt} = Refunds.allocation(booking.id)
        with {:ok, _} <- Payments.release(attempt, DateTime.utc_now()), do: :ok

      %Booking{status: :confirmed} ->
        with {:ok, _} <- Repo.update(change(booking, status: :cancelled)),
             :ok <-
               funding_transition(booking, :cancelled, :studio, row.actor_id, "shift_cancelled"),
             :ok <- Projection.invalidate_spans([Occupancy.release(booking.occupancy_id)]),
             {:ok, _} <-
               Event.record(booking, {:staff, row.actor_id}, :cancelled, "shift_cancelled"),
             do: :ok

      _ ->
        :ok
    end
  end

  def cancel(actor, org, key, booking_id, reason),
    do: transition(actor, org, key, booking_id, :cancelled, reason)

  def cancel_on_customer_request(actor, org, key, booking_id, reason) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      transition_as(member, org, key, booking_id, :cancelled, reason, :customer)
    end)
  end

  def complete(actor, org, key, booking_id, reason),
    do: transition(actor, org, key, booking_id, :completed, reason)

  def no_show(actor, org, key, booking_id, reason),
    do: transition(actor, org, key, booking_id, :no_show, reason)

  def preview_correction(actor, org, id, revision, target)
      when is_integer(id) and is_integer(revision) and
             target in [:confirmed, :completed, :no_show] do
    correction_scope(actor, org, id, fn member, booking ->
      with :ok <- correction_revision(booking, revision),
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
              with :ok <- correction_revision(booking, revision),
                   {:ok, state} <- correction_state(member, booking, target),
                   :ok <- verify_correction(token, actor, org, booking, target, state),
                   {:ok, result} <-
                     apply_correction(member, booking, target, state, String.trim(reason)) do
                {:ok, [result]}
              end
            end,
            &{:ok, &1}
          )
        end
      end)
      |> case do
        {:ok, [result]} ->
          Phoenix.PubSub.broadcast(
            Ritmica.PubSub,
            Ritmica.Scheduling.Visit.topic(org, id),
            :visit_changed
          )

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
    Payments.managed(actor, org, fn member ->
      with {:ok, booking} <- lock_booking(member, org, id), do: fun.(member, booking)
    end)
  end

  defp correction_revision(%Booking{revision: revision}, revision), do: :ok
  defp correction_revision(booking, _), do: {:error, {:stale, booking.revision}}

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
             seat_available?(session, booking.customer_id) do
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
         true <- Scheduling.fits?(branch, booking.performer_id, span),
         {:ok, occupancy} <- Occupancy.reserve(branch, booking.performer_id, span) do
      {:ok, [status: :confirmed, attendance: :arrived, occupancy_id: occupancy.id], [occupancy]}
    else
      false -> {:error, :unavailable}
      error -> error
    end
  end

  defp correction_slot(booking, :no_show, context) do
    {:ok, [status: :no_show], List.wrap(released_span(booking, :no_show, context))}
  end

  defp correction_slot(_, :completed, _), do: {:ok, [status: :completed], []}

  def cancel_own({:customer, account_id} = scope, org, key, booking_id, reason)
      when is_integer(account_id) and is_integer(org) do
    Repo.transact(fn -> transition_as(scope, org, key, booking_id, :cancelled, reason) end)
  end

  def reschedule(actor, org, key, booking_id, request) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      reschedule_as(member, org, key, booking_id, request)
    end)
  end

  def staff_reschedule(actor, org, key, booking_id, revision, request)
      when is_integer(revision) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      reschedule_as(member, org, key, booking_id, request, revision)
    end)
  end

  def staff_transition(actor, org, key, booking_id, revision, status, reason, initiative)
      when is_integer(revision) and status in [:cancelled, :completed, :no_show] and
             initiative in [:studio, :customer] do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      transition_as(member, org, key, booking_id, status, reason, initiative, revision)
    end)
  end

  def reschedule_own({:customer, account_id} = scope, org, key, booking_id, request)
      when is_integer(account_id) and is_integer(org) do
    Repo.transact(fn -> reschedule_as(scope, org, key, booking_id, request) end)
  end

  defp book_as(scope, org, key, customer_ref, requests, funding \\ :none) do
    with {:ok, requests} <- normalize_requests(requests) do
      payload_customer = without_contact_flow(customer_ref)

      payload =
        if match?({:pass, _}, funding),
          do: {identity(scope), payload_customer, requests, funding},
          else: {identity(scope), payload_customer, requests}

      Command.run(
        org,
        "book",
        key,
        payload,
        fn -> execute_book(scope, org, customer_ref, requests, funding) end,
        &replay(scope, org, &1)
      )
      |> case do
        {:ok, ids} when funding == :public_checkout -> Payments.public_result(org, ids)
        result -> result
      end
    end
  end

  defp execute_book(scope, org, customer_ref, requests, funding \\ :none) do
    with :ok <- admission(scope, org),
         {:ok, context} <- lock_resources(scope, org, requests),
         {:ok, customer} <-
           resolve_customer(scope, org, customer_ref, context.branches[hd(requests).branch_id]),
         :ok <- Ritmica.EmailContacts.attach_draft(customer, contact_flow_id(customer_ref)),
         :ok <- Customers.store_public_consents(customer, contact_consents(customer_ref)) do
      tracking =
        case customer_ref do
          {:contact, attrs} -> Map.get(attrs, :attribution)
          %{} = attrs -> Map.get(attrs, :attribution)
          _ -> nil
        end

      create_all(
        scope,
        customer.id,
        requests,
        Map.put(context, :attribution, tracking),
        nil,
        [],
        funding
      )
    end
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
               {:ok, context} <- lock_resources(scope, org, [request], original),
               :ok <- can_change(scope, original, context, :reschedule),
               {:ok, old_span} <- change_status(original, :cancelled, context),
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

  defp transition(actor, org, key, booking_id, status, reason) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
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
          if(initiative == :customer and match?(%Membership{}, scope),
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

  defp with_revision(payload, nil), do: payload
  defp with_revision(payload, revision), do: {payload, revision}

  defp check_revision(_, nil), do: :ok
  defp check_revision(booking, revision), do: correction_revision(booking, revision)

  defp lock_booking(scope, org, id) do
    with {:ok, booking} <- scoped_booking(scope, org, id) do
      Access.found(
        Repo.one(from(b in Booking, where: b.id == ^booking.id, lock: "FOR NO KEY UPDATE"))
      )
    end
  end

  defp scoped_booking(%Membership{} = member, _, id), do: Journal.note_target(member, id)

  defp scoped_booking({:customer, _} = scope, org, id) do
    with {:ok, booking} <- Access.found(Repo.get_by(Booking, organization_id: org, id: id)),
         {:ok, _} <- Scope.customer(scope, org, booking.customer_id) do
      {:ok, booking}
    end
  end

  defp replay(:guest, _, ids), do: {:ok, ids}

  defp replay(scope, org, ids) do
    if Enum.all?(ids, &match?({:ok, _}, scoped_booking(scope, org, &1))),
      do: {:ok, ids},
      else: {:error, :not_found}
  end

  defp admission(%Membership{}, _), do: :ok

  defp admission(:guest, org) do
    with :ok <- Scope.allow_public(org),
         false <- Publication.required?(org) do
      :ok
    else
      true -> {:error, :contact_required}
      error -> error
    end
  end

  defp admission(_, org), do: Scope.allow_public(org)

  defp without_contact_flow({:contact, attrs}), do: {:contact, without_contact_flow(attrs)}
  defp without_contact_flow(%{} = attrs), do: Map.delete(attrs, :email_contact_flow_id)
  defp without_contact_flow(other), do: other

  defp contact_flow_id({:contact, attrs}), do: contact_flow_id(attrs)
  defp contact_flow_id(%{} = attrs), do: Map.get(attrs, :email_contact_flow_id)
  defp contact_flow_id(_), do: nil

  defp contact_consents({:contact, attrs}), do: Map.get(attrs, :consents, [])
  defp contact_consents(%{} = attrs), do: Map.get(attrs, :consents, [])
  defp contact_consents(_), do: []

  defp resolve_customer(%Membership{} = member, _, id, _),
    do: Customers.scoped_customer(member, id)

  defp resolve_customer({:customer, account}, org, {:contact, attrs}, branch),
    do: Customers.upsert_public_contact(account, org, branch.id, attrs)

  defp resolve_customer({:customer, _} = scope, org, id, _), do: Scope.customer(scope, org, id)

  defp resolve_customer(:guest, org, attrs, branch) do
    %Customer{organization_id: org, branch_id: branch.id}
    |> Customer.changeset(attrs, [:name, :phone])
    |> Repo.insert()
  end

  defp lock_resources(scope, org, requests, original \\ nil) do
    branch_ids = Enum.map(requests, & &1.branch_id) ++ original_value(original, :branch_id)

    session_ids =
      Enum.flat_map(requests, &optional_id(&1, :session_id)) ++
        original_value(original, :session_id)

    with {:ok, branches} <- lock_branches(scope, org, branch_ids) do
      sessions = Map.new(Session.lock_many(org, session_ids), &{&1.id, &1})
      performers = candidate_performers(branches, requests, scope)
      ids = Map.values(performers) |> List.flatten()
      Scope.lock_performers(org, ids ++ original_value(original, :performer_id), :write)

      {:ok,
       %{branches: branches, sessions: sessions, performers: performers, now: DateTime.utc_now()}}
    end
  end

  defp original_value(nil, _), do: []
  defp original_value(original, field), do: optional_id(original, field)

  defp optional_id(map, field) do
    case Map.get(map, field) do
      nil -> []
      id -> [id]
    end
  end

  defp lock_branches(scope, org, ids) do
    ids
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce_while({:ok, %{}}, fn id, {:ok, branches} ->
      case Scope.branch(scope, org, id) do
        {:ok, branch} -> {:cont, {:ok, Map.put(branches, id, branch)}}
        error -> {:halt, error}
      end
    end)
  end

  defp candidate_performers(branches, requests, scope) do
    for %{service_id: service_id, performer_id: performer_id} = request <- requests, into: %{} do
      offers = Offers.for_service(branches[request.branch_id], service_id, performer_id, scope)
      {request, Enum.map(offers, & &1.performer_id)}
    end
  end

  defp create_all(scope, customer_id, requests, context, original_id, old_spans, funding \\ :none) do
    results =
      Enum.map(requests, fn request ->
        {request, create(scope, customer_id, request, context, original_id)}
      end)

    conflicts =
      for {request, {:error, :unavailable}} <- results, do: Map.drop(request, [:comment])

    failure =
      Enum.find_value(results, fn
        {_, {:error, reason}} when reason != :unavailable -> {:error, reason}
        _ -> nil
      end)

    cond do
      failure ->
        failure

      conflicts != [] ->
        {:error, {:unavailable, Enum.uniq(conflicts)}}

      true ->
        {bookings, spans} =
          Enum.unzip(for {_, {:ok, booking, span}} <- results, do: {booking, span})

        with {:ok, held} <- fund(bookings, funding),
             :ok <- record_created(bookings, held, original_id),
             :ok <- Projection.invalidate_spans(spans ++ old_spans) do
          {:ok, Enum.map(bookings, & &1.id)}
        end
    end
  end

  defp create(scope, customer_id, request, context, original_id) do
    branch = context.branches[request.branch_id]

    with {:ok, terms} <- allocate(scope, branch, request, customer_id, context),
         {:ok, booking} <- insert_booking(scope, branch, request, customer_id, original_id, terms),
         {:ok, _} <- Ritmica.Analytics.capture(booking, context[:attribution]) do
      {:ok, booking, terms.occupancy}
    end
  end

  defp allocate(scope, branch, %{session_id: id}, customer_id, context) do
    with %Session{branch_id: branch_id, cancelled_at: nil} = session when branch_id == branch.id <-
           context.sessions[id],
         [offer] <-
           Offers.for_service(branch, session.service_id, session.performer_id, scope, true),
         true <- Calendar.in_booking_window?(session.starts_at, branch, context.now),
         false <- Ritmica.ShiftCancellations.session_closing?(session.id),
         true <- seat_available?(session, customer_id) do
      {:ok,
       %{
         offer: offer,
         starts_at: session.starts_at,
         ends_at: session.ends_at,
         session_id: session.id,
         duration_minutes: DateTime.diff(session.ends_at, session.starts_at, :minute),
         buffer_before_minutes: session.buffer_before_minutes,
         buffer_after_minutes: session.buffer_after_minutes,
         performer_id: nil,
         occupancy_id: nil,
         occupancy: Repo.get!(Occupancy, session.occupancy_id)
       }}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp allocate(scope, branch, request, _customer_id, context) do
    if Calendar.allowed_start?(request.starts_at, branch, context.now) do
      offers = Offers.for_service(branch, request.service_id, request.performer_id, scope, true)
      ids = context.performers[request]

      Enum.reduce_while(offers, {:error, :unavailable}, fn offer, unavailable ->
        ends_at = DateTime.add(request.starts_at, offer.duration_minutes, :minute)
        span = Calendar.occupied_span(request.starts_at, ends_at, offer)

        with true <-
               offer.performer_id in ids and Scheduling.fits?(branch, offer.performer_id, span),
             {:ok, occupancy} <- Occupancy.reserve(branch, offer.performer_id, span) do
          {:halt,
           {:ok,
            %{
              offer: offer,
              starts_at: request.starts_at,
              ends_at: ends_at,
              session_id: nil,
              duration_minutes: offer.duration_minutes,
              buffer_before_minutes: offer.buffer_before_minutes,
              buffer_after_minutes: offer.buffer_after_minutes,
              performer_id: offer.performer_id,
              occupancy_id: occupancy.id,
              occupancy: occupancy
            }}}
        else
          _ -> {:cont, unavailable}
        end
      end)
    else
      {:error, :unavailable}
    end
  end

  defp seat_available?(session, customer_id) do
    query =
      from(b in Booking,
        where: b.session_id == ^session.id and b.status in [:confirmed, :completed]
      )

    {taken, duplicate} =
      Repo.one(
        from(b in query,
          select: {count(b.id), filter(count(b.id), b.customer_id == ^customer_id)}
        )
      )

    taken < session.capacity and duplicate == 0
  end

  defp insert_booking(scope, branch, request, customer_id, original_id, terms) do
    {source, actor_id} = identity(scope)
    snapshot = Map.take(terms, [:duration_minutes, :buffer_before_minutes, :buffer_after_minutes])

    snapshot =
      Map.merge(snapshot, Map.take(terms.offer, [:service_name, :performer_name, :performer_id]))

    snapshot =
      snapshot
      |> Map.put(:policy, %{
        cancellation_notice_minutes: branch.cancellation_notice_minutes,
        booking_notice_minutes: branch.booking_notice_minutes,
        booking_step_minutes: branch.booking_step_minutes,
        booking_horizon_days: branch.booking_horizon_days,
        time_zone: branch.time_zone
      })
      |> stringify_keys()

    {price, discount} =
      Ritmica.CRM.price(
        branch.organization_id,
        customer_id,
        terms.offer.service_id,
        terms.offer.price_minor,
        original_id,
        terms.offer.currency
      )

    snapshot = if discount, do: Map.put(snapshot, "discount", discount), else: snapshot

    Repo.insert(%Booking{
      organization_id: branch.organization_id,
      branch_id: branch.id,
      service_id: terms.offer.service_id,
      customer_id: customer_id,
      performer_id: terms.performer_id,
      session_id: terms.session_id,
      occupancy_id: terms.occupancy_id,
      starts_at: terms.starts_at,
      ends_at: terms.ends_at,
      terms: snapshot,
      price_minor: price,
      currency: terms.offer.currency,
      comment: request.comment,
      rescheduled_from_id: original_id,
      source: source,
      actor_id: actor_id
    })
  end

  defp fund(_, :none), do: {:ok, false}
  defp fund(bookings, :public_checkout), do: Payments.hold(hd(bookings).organization_id, bookings)

  defp fund(bookings, {:pass, id}) do
    with :ok <- Passes.reserve(id, bookings), do: {:ok, false}
  end

  defp record_created(bookings, true, _) do
    ids = Enum.map(bookings, & &1.id)
    Repo.update_all(from(b in Booking, where: b.id in ^ids), set: [payment_hold: true])
    :ok
  end

  defp record_created(bookings, false, related) do
    Enum.reduce_while(bookings, :ok, fn booking, :ok ->
      case Event.record(booking, {booking.source, booking.actor_id}, :confirmed, nil, related) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  @doc false
  def finish_payment_hold(shares, action) do
    ids = Enum.map(shares, & &1.booking_id)

    bookings =
      Repo.all(
        from(b in Booking,
          where: b.id in ^ids and b.payment_hold,
          order_by: b.id,
          lock: "FOR NO KEY UPDATE"
        )
      )

    Enum.reduce_while(bookings, :ok, fn booking, :ok ->
      case finish_hold(booking, action) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp finish_hold(booking, :confirm) do
    with {:ok, booking} <- Repo.update(change(booking, payment_hold: false)),
         {:ok, _} <- Event.record(booking, {booking.source, booking.actor_id}, :confirmed),
         do: :ok
  end

  defp finish_hold(booking, :release) do
    with {:ok, _} <- Repo.update(change(booking, payment_hold: false, status: :cancelled)) do
      span =
        if booking.session_id,
          do: Repo.get!(Occupancy, Repo.get!(Session, booking.session_id).occupancy_id),
          else: Occupancy.release(booking.occupancy_id)

      Projection.invalidate_spans([span])
    end
  end

  defp transition_allowed(booking, _), do: confirm_active(booking)

  defp funding_transition(booking, status, initiative, actor, reason) do
    with :ok <- Passes.transition(booking, status, initiative, actor),
         :ok <- Certificates.transition(booking, status, initiative, actor),
         do: Refunds.transition(booking, status, initiative, actor, reason)
  end

  defp stringify_keys(map) do
    Map.new(map, fn {k, v} ->
      {Atom.to_string(k), if(is_map(v), do: stringify_keys(v), else: v)}
    end)
  end

  defp confirm_active(%Booking{status: :confirmed, payment_hold: false}), do: :ok
  defp confirm_active(_), do: {:error, :invalid_transition}

  defp can_change(scope, original, context, action) do
    performer_id = current_performer(original, context)

    cond do
      not Scope.performer_allowed?(scope, performer_id) ->
        {:error, :not_found}

      match?({:customer, _}, scope) ->
        minutes = original.terms["policy"]["cancellation_notice_minutes"]
        deadline = DateTime.add(original.starts_at, -minutes, :minute)

        funded =
          Refunds.funded?(original.id) or Passes.covered?(original.id) or
            Certificates.credit(original.id) > 0

        deadline = if action == :reschedule and funded, do: original.starts_at, else: deadline

        if (action == :cancel and funded) or Calendar.before?(context.now, deadline),
          do: :ok,
          else: {:error, :deadline_passed}

      true ->
        :ok
    end
  end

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

  defp change_status(booking, status, context) do
    with {:ok, _} <- booking |> change(status: status) |> Repo.update() do
      {:ok, released_span(booking, status, context)}
    end
  end

  defp released_span(%Booking{occupancy_id: id}, status, _)
       when not is_nil(id) and status in [:cancelled, :no_show],
       do: Occupancy.release(id)

  defp released_span(%Booking{session_id: id}, status, context)
       when status in [:cancelled, :no_show],
       do: Repo.get!(Occupancy, context.sessions[id].occupancy_id)

  defp released_span(_, _, _), do: nil

  defp identity(%Membership{account_id: id}), do: {:staff, id}
  defp identity(:guest), do: {:guest, nil}
  defp identity({:customer, _} = identity), do: identity

  defp weekly_starts(branch, %{first_day: day, time: time, count: count} = recurrence),
    do: Recurrence.weekly(branch, day, time, count, Map.get(recurrence, :every_weeks, 1))

  defp weekly_starts(_, _), do: {:error, :invalid_recurrence}

  defp normalize_requests(requests) when is_list(requests) and length(requests) in 1..104 do
    requests
    |> Enum.map(&normalize_request/1)
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, request}, {:ok, acc} -> {:cont, {:ok, [request | acc]}}
      error, _ -> {:halt, error}
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      error -> error
    end
  end

  defp normalize_requests(_), do: {:error, :invalid_requests}

  defp normalize_request(%{branch_id: branch_id} = request) when is_integer(branch_id) do
    comment = Map.get(request, :comment)

    with true <- is_nil(comment) or valid_text?(comment, 5_000),
         {:ok, selection} <- selection(request) do
      {:ok, Map.merge(selection, %{branch_id: branch_id, comment: comment})}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp normalize_request(_), do: {:error, :invalid_selection}

  defp selection(%{session_id: id} = attrs) when is_integer(id) do
    if Map.has_key?(attrs, :service_id) or Map.has_key?(attrs, :starts_at) or
         Map.has_key?(attrs, :performer_id),
       do: {:error, :invalid_selection},
       else: {:ok, %{session_id: id}}
  end

  defp selection(%{service_id: id, starts_at: %DateTime{} = starts_at} = attrs)
       when is_integer(id) do
    performer = Map.get(attrs, :performer_id, :any)

    if performer == :any or is_integer(performer),
      do: {:ok, %{service_id: id, starts_at: Calendar.utc(starts_at), performer_id: performer}},
      else: {:error, :invalid_selection}
  end

  defp selection(_), do: {:error, :invalid_selection}

  defp valid_text?(text, max) when is_binary(text),
    do: String.valid?(text) and not String.contains?(text, <<0>>) and String.length(text) <= max

  defp valid_text?(_, _), do: false
end
