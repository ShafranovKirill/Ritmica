defmodule Ritmica.Scheduling.Reschedule do
  @moduledoc false

  import Ritmica.Scheduling.BookingAllocation, only: [create_all: 6, normalize_requests: 2]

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

  alias Ritmica.{Access, Certificates, Passes, Payments, Repo}
  alias Ritmica.Command
  alias Ritmica.Scheduling.{Booking, Event}

  def reschedule(actor, org, key, booking_id, request) do
    Access.run_locked(actor, org, :reschedule, "FOR SHARE", fn member ->
      reschedule_as(member, org, key, booking_id, request)
    end)
  end

  @doc """
  Move an authorized booking at the expected revision. The same key replays the
  replacement ID. A stale revision or unavailable target leaves both days intact.
  """
  @spec staff_reschedule(
          pos_integer(),
          pos_integer(),
          String.t(),
          pos_integer(),
          integer(),
          map()
        ) ::
          {:ok, [pos_integer()]} | {:error, term()}
  def staff_reschedule(actor, org, key, booking_id, revision, request)
      when is_integer(revision) do
    Access.run_locked(actor, org, :reschedule, "FOR SHARE", fn member ->
      reschedule_as(member, org, key, booking_id, request, revision)
    end)
  end

  def staff_edit(actor, org, key, booking_id, revision, request, customer_id)
      when is_integer(revision) and is_integer(customer_id) do
    Access.run_locked(actor, org, :reschedule, "FOR SHARE", fn member ->
      reschedule_as(member, org, key, booking_id, request, revision, customer_id)
    end)
  end

  def reschedule_own({:customer, account_id} = scope, org, key, booking_id, request)
      when is_integer(account_id) and is_integer(org) do
    Ritmica.OrganizationStorage.run(org, fn ->
      Ritmica.Audit.with_source(:customer, account_id, fn ->
        reschedule_as(scope, org, key, booking_id, request)
      end)
    end)
  end

  defp reschedule_as(scope, org, key, booking_id, request, revision \\ nil, customer_id \\ nil)

  defp reschedule_as(scope, org, key, booking_id, request, revision, customer_id)
       when is_integer(booking_id) do
    with {:ok, [request]} <- normalize_requests([request], scope) do
      Command.run(
        org,
        "reschedule",
        key,
        with_revision(
          if(customer_id,
            do: {identity(scope), booking_id, customer_id, request},
            else: {identity(scope), booking_id, request}
          ),
          revision
        ),
        fn ->
          with :ok <- admission(scope, org),
               {:ok, original} <- lock_booking(scope, org, booking_id),
               :ok <- check_revision(original, revision),
               :ok <- confirm_active(original),
               :ok <- allow_customer_change(scope, original, customer_id),
               request = request |> keep_editor_options(original) |> keep_space(original),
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
                 create_all(
                   scope,
                   customer_id || original.customer_id,
                   [request],
                   context,
                   original.id,
                   [
                     old_span
                   ]
                 ),
               replacement = Repo.get!(Booking, id),
               :ok <- Payments.move(original, replacement),
               :ok <- Passes.move(original, replacement),
               :ok <- Certificates.move(original, replacement),
               :ok <- Event.record_reschedule(original, replacement, identity(scope)) do
            {:ok, [id]}
          end
        end,
        fn ids ->
          with {:ok, _} <- replay(scope, org, [booking_id]), do: replay(scope, org, ids)
        end
      )
    end
  end

  defp reschedule_as(_, _, _, _, _, _, _), do: {:error, :not_found}

  defp allow_customer_change(_scope, original, id) when is_nil(id) or original.customer_id == id,
    do: :ok

  defp allow_customer_change(member, original, id) do
    with {:ok, _} <- Ritmica.Customers.scoped_customer(member, id) do
      if Payments.allocation(original.id) || Passes.covered?(original.id) ||
           Certificates.credit(original.id) > 0,
         do: {:error, :payment_adjustment_required},
         else: :ok
    end
  end

  defp keep_space(%{admin_space_required: true, branch_id: branch_id} = request, booking)
       when branch_id == booking.branch_id do
    Map.put_new(request, :space_id, booking.space_id)
  end

  defp keep_space(request, _booking), do: request

  defp keep_editor_options(%{service_id: id} = request, %{service_id: id} = booking) do
    options =
      for key <- [:duration_minutes, :buffer_after_minutes],
          value = booking.terms["editor_#{key}"],
          into: %{},
          do: {key, value}

    Map.merge(Map.put(options, :editor_fields, booking.editor_fields), request)
  end

  defp keep_editor_options(request, _), do: request

  defp preserve_seats(%{session_id: _} = request, %{seats: seats}) when seats > 1,
    do: {:ok, Map.put(request, :seats, seats)}

  defp preserve_seats(_, %{seats: seats}) when seats > 1, do: {:error, :invalid_selection}
  defp preserve_seats(request, _), do: {:ok, Map.delete(request, :seats)}
end
