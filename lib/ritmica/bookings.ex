defmodule Ritmica.Bookings do
  @moduledoc """
  Booking commands accept trusted staff account IDs or authenticated client scopes.
  Public callers select a published organization by slug and supply guest contact data.
  All successful commands return the immutable list of affected booking IDs.
  """
  import Ecto.Changeset
  import Ecto.Query
  import Ritmica.Scheduling.BookingTransition, only: [funding_transition: 5]

  import Ritmica.Scheduling.BookingAllocation,
    only: [create_all: 7, normalize_requests: 2]

  import Ritmica.Scheduling.BookingScope,
    only: [admission: 2, identity: 1, lock_resources: 3, replay: 3]

  alias Ritmica.{
    Access,
    Audit,
    Customers,
    OrganizationStorage,
    Payments,
    Repo,
    Scheduling
  }

  alias Ritmica.Payments.Refunds
  alias Ritmica.Customers.Customer
  alias Ritmica.Identity.Membership

  alias Ritmica.Command

  alias Ritmica.Scheduling.{
    AttendanceCorrection,
    BookingTransition,
    Reschedule,
    Booking,
    Event,
    Occupancy,
    Projection,
    Recurrence,
    Scope,
    Session
  }

  def book(actor, org, key, customer_id, requests) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      book_as(member, org, key, customer_id, requests)
    end)
  end

  def book_with_pass(actor, org, key, customer_id, requests, pass_id) when is_integer(pass_id) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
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
    OrganizationStorage.run(org, fn ->
      book_as(scope, org, key, customer_id, requests, {:pass, pass_id})
    end)
  end

  def book_weekly(actor, org, key, customer_id, %{branch_id: branch_id} = request, recurrence)
      when is_map(recurrence) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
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
                 normalize_requests(Enum.map(starts, &Map.put(request, :starts_at, &1)), member) do
            execute_book(member, org, customer_id, requests)
          end
        end,
        &replay(member, org, &1)
      )
    end)
  end

  def book_for_customer({:customer, account_id} = scope, org, key, customer_id, requests)
      when is_integer(account_id) and is_integer(org) do
    OrganizationStorage.run(org, fn ->
      book_as(scope, org, key, customer_id, requests, :public_checkout)
    end)
  end

  def public_book(slug, key, contact, requests) when is_map(contact) do
    with {:ok, org} <- Scope.public_organization(slug) do
      OrganizationStorage.run(org.id, fn ->
        book_as(
          :guest,
          org.id,
          key,
          Map.take(contact, [:name, :phone]),
          requests,
          :public_checkout
        )
      end)
    end
  end

  @doc false
  def book_published_guest(org, key, contact, requests)
      when is_integer(org) and is_map(contact) do
    OrganizationStorage.run(org, fn ->
      book_as(:guest, org, key, contact, requests, :public_checkout)
    end)
  end

  @doc false
  def public_for_account(account_id, org, key, contact, requests, pass_id \\ nil)
      when is_integer(account_id) and is_map(contact) and (is_nil(pass_id) or is_integer(pass_id)) do
    funding = if pass_id, do: {:pass, pass_id}, else: :public_checkout

    OrganizationStorage.run(org, fn ->
      book_as({:customer, account_id}, org, key, {:contact, contact}, requests, funding)
    end)
  end

  def cancel_session(actor, org, _key, session_id, _reason) do
    Access.run(actor, org, :bulk, fn member ->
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

  defp book_as(scope, org, key, customer_ref, requests, funding \\ :none) do
    with {:ok, requests} <- normalize_requests(requests, scope) do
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
        fn ->
          {kind, actor} = identity(scope)

          Audit.with_source(kind, actor, fn ->
            execute_book(scope, org, customer_ref, requests, funding)
          end)
        end,
        &replay(scope, org, &1)
      )
      |> case do
        {:ok, ids} when funding == :public_checkout -> Payments.public_result(org, ids)
        result -> result
      end
    end
  end

  defp execute_book(scope, org, customer_ref, requests, funding \\ :none) do
    booking_form = contact_form(customer_ref)
    classic = classic_form?(customer_ref)

    with :ok <- if(booking_form, do: Scope.allow_public(org), else: admission(scope, org)),
         {:ok, context} <- lock_resources(scope, org, requests),
         {:ok, customer} <-
           resolve_customer(scope, org, customer_ref, context.branches[hd(requests).branch_id]),
         {:ok, local} <- Customers.local_link(customer, hd(requests).branch_id),
         :ok <-
           Ritmica.EmailContacts.attach_draft(
             %{local | account_id: customer.account_id},
             contact_flow_id(customer_ref)
           ),
         :ok <-
           Customers.store_public_consents(
             %{local | account_id: customer.account_id},
             contact_consents(customer_ref)
           ) do
      tracking =
        case customer_ref do
          {:contact, attrs} -> Map.get(attrs, :attribution)
          %{} = attrs -> Map.get(attrs, :attribution)
          _ -> nil
        end

      create_all(
        scope,
        local.id,
        requests,
        Map.merge(context, %{
          attribution: tracking,
          booking_form: booking_form,
          booking_journey: contact_journey(customer_ref),
          classic: classic,
          conditional_path: conditional_path?(customer_ref)
        }),
        nil,
        [],
        funding
      )
    end
  end

  defp without_contact_flow({:contact, attrs}), do: {:contact, without_contact_flow(attrs)}

  defp without_contact_flow(%{} = attrs) do
    payload =
      Map.drop(attrs, [
        :email_contact_flow_id,
        :booking_journey,
        :booking_form,
        :legacy_form,
        :classic,
        :conditional_path
      ])

    case attrs do
      %{booking_form: %{form_id: id}, legacy_form: false} -> Map.put(payload, :form_id, id)
      _ -> payload
    end
  end

  defp without_contact_flow(other), do: other

  defp conditional_path?({:contact, attrs}), do: conditional_path?(attrs)
  defp conditional_path?(%{conditional_path: true}), do: true
  defp conditional_path?(_), do: false

  defp classic_form?({:contact, attrs}), do: classic_form?(attrs)
  defp classic_form?(%{classic: true}), do: true
  defp classic_form?(_), do: false

  defp contact_form({:contact, attrs}), do: contact_form(attrs)
  defp contact_form(%{} = attrs), do: attrs[:booking_form]
  defp contact_form(_), do: nil

  defp contact_journey({:contact, attrs}), do: contact_journey(attrs)
  defp contact_journey(%{} = attrs), do: Map.get(attrs, :booking_journey)
  defp contact_journey(_), do: nil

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
    |> Ecto.Changeset.validate_required([:phone])
    |> Repo.insert()
  end

  defp weekly_starts(branch, %{first_day: day, time: time, count: count} = recurrence),
    do: Recurrence.weekly(branch, day, time, count, Map.get(recurrence, :every_weeks, 1))

  defp weekly_starts(_, _), do: {:error, :invalid_recurrence}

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
