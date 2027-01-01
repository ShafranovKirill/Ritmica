defmodule Ritmica.Scheduling.BookingReservations do
  @moduledoc "Staff-only series slots held until a customer is assigned or the slot is released."
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.{Access, OrganizationStorage, Repo}
  alias Ritmica.Scheduling.Directory.Service

  alias Ritmica.Command

  alias Ritmica.Scheduling.{
    BookingAllocation,
    BookingEditor,
    BookingScope,
    Calendar,
    Occupancy,
    Projection,
    Scope
  }

  schema "booking_reservations" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:parent_booking_id, :id)
    field(:occupancy_id, :id)
    field(:service_id, :id)
    field(:room, :string, virtual: true)
    belongs_to(:space, Ritmica.Scheduling.Directory.Space)
    field(:performer_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:buffer_after_minutes, :integer)
    field(:cancelled_at, :utc_datetime_usec)
    field(:converted_booking_id, :id)
    timestamps(type: :utc_datetime_usec)
  end

  def create(actor, org, key, parent_id, requests) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      with {:ok, parent} <- BookingScope.lock_booking(member, org, parent_id),
           {:ok, requests} <- BookingAllocation.normalize_requests(requests, member),
           true <-
             Enum.all?(
               requests,
               &(Map.get(&1, :service_id) == parent.service_id and
                   &1.branch_id == parent.branch_id and
                   Map.get(&1, :performer_id) == parent.performer_id)
             ) do
        requests = Enum.map(requests, &Map.put_new(&1, :space_id, parent.space_id))

        Command.run(
          org,
          "reserve_series",
          key,
          {actor, parent_id, requests},
          fn ->
            with {:ok, context} <- BookingScope.lock_resources(member, org, requests) do
              reserve_all(member, parent_id, requests, context)
            end
          end,
          &{:ok, &1}
        )
      else
        false -> {:error, :invalid_requests}
        error -> error
      end
    end)
  end

  defp reserve_all(member, parent_id, requests, context) do
    results =
      Enum.map(requests, fn req ->
        branch = context.branches[req.branch_id]

        with {:ok, terms} <- BookingAllocation.reserve_series_slot(member, branch, req, context) do
          row = %__MODULE__{
            organization_id: member.organization_id,
            branch_id: branch.id,
            service_id: req.service_id,
            performer_id: terms.performer_id,
            occupancy_id: terms.occupancy_id,
            space_id: terms[:space_id],
            parent_booking_id: parent_id,
            starts_at: terms.starts_at,
            ends_at: terms.ends_at,
            buffer_after_minutes: terms.buffer_after_minutes
          }

          {Repo.insert!(row).id, terms.occupancy}
        else
          {:error, :unavailable} -> {:unavailable, req}
          {:error, {:space, _} = reason} -> {:error, reason}
        end
      end)

    case {Enum.find(results, &match?({:error, _}, &1)),
          for({:unavailable, req} <- results, do: req)} do
      {{:error, _} = error, _} ->
        error

      {nil, []} ->
        {ids, spans} = Enum.unzip(results)
        with :ok <- Projection.invalidate_spans(spans), do: {:ok, ids}

      {nil, conflicts} ->
        {:error, {:unavailable, conflicts}}
    end
  end

  def convert(actor, org, branch, id, key, customer, request) do
    edit(actor, org, branch, id, key, "convert_reservation", {customer, request}, fn row,
                                                                                     member ->
      Projection.batch(fn ->
        with true <- request.branch_id == branch,
             {:ok, _} <- BookingScope.lock_resources(member, org, [request], row),
             {:ok, locked} <- lock_active(id),
             :ok <- release(locked),
             request = Map.put_new(request, :space_id, locked.space_id),
             {:ok, [booking_id]} <- BookingEditor.create(actor, org, key, customer, [request]),
             {:ok, _} <-
               Repo.update(Ecto.Changeset.change(locked, converted_booking_id: booking_id)) do
          {:ok, [booking_id]}
        else
          false -> {:error, :invalid_input}
          error -> error
        end
      end)
    end)
  end

  @doc """
  Release an active, authorized reservation once. Replays return its ID.
  A missing or converted reservation cannot release another occupancy.
  """
  @spec cancel(pos_integer(), pos_integer(), pos_integer(), pos_integer(), String.t()) ::
          {:ok, [pos_integer()]} | {:error, term()}
  def cancel(actor, org, branch, id, key) do
    edit(actor, org, branch, id, key, "cancel_reservation", nil, fn row, member ->
      with {:ok, _} <- BookingScope.lock_resources(member, org, [], row),
           {:ok, locked} <- lock_active(id),
           :ok <- release(locked),
           {:ok, _} <-
             Repo.update(Ecto.Changeset.change(locked, cancelled_at: DateTime.utc_now())) do
        {:ok, [id]}
      end
    end)
  end

  defp edit(actor, org, branch, id, key, operation, payload, fun) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      with {:ok, _} <- Access.branch(member, branch),
           {:ok, row} <- Access.found(Repo.get_by(__MODULE__, id: id, branch_id: branch)),
           true <- Scope.performer_allowed?(member, row.performer_id) do
        Command.run(
          org,
          operation,
          key,
          {actor, id, payload},
          fn -> fun.(row, member) end,
          &{:ok, &1}
        )
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp lock_active(id),
    do: Access.found(Repo.one(from(r in active(), where: r.id == ^id, lock: "FOR UPDATE")))

  defp release(row) do
    occupancy = Occupancy.release(row.occupancy_id)
    Projection.invalidate_spans([occupancy])
  end

  defp active,
    do: from(r in __MODULE__, where: is_nil(r.cancelled_at) and is_nil(r.converted_booking_id))

  def list(actor, org, branch_id, day, days, filters) do
    Ritmica.Access.for_account(actor, org, :journal, fn context, member ->
      opts = [prefix: OrganizationStorage.prefix(context)]

      with {:ok, branch} <- Access.branch(member, branch_id, opts) do
        period(member, branch, day, days, filters, opts)
      end
    end)
  end

  def period(member, branch, day, days, filters, opts) do
    {first, _} = Calendar.bounds(day, branch)
    {_, last} = Calendar.bounds(Date.add(day, days - 1), branch)

    q =
      from(r in active(),
        join: p in subquery(Scope.performers(member)),
        on: p.id == r.performer_id,
        join: s in Service,
        on: s.id == r.service_id,
        left_join: space in Ritmica.Scheduling.Directory.Space,
        on: space.id == r.space_id and space.branch_id == r.branch_id,
        where: r.branch_id == ^branch.id and r.starts_at < ^last and r.ends_at > ^first,
        order_by: [r.starts_at, r.id],
        select: %{
          reservation: r,
          trainer: p.name,
          service: s.name,
          room: space.name
        }
      )

    q = if ids = filters[:performer_ids], do: where(q, [r], r.performer_id in ^ids), else: q
    q = if id = filters[:performer_id], do: where(q, [r], r.performer_id == ^id), else: q
    q = if id = filters[:service_id], do: where(q, [r], r.service_id == ^id), else: q

    if Enum.any?(
         [:payment_status, :payment_hold, :attendance, :status],
         &Map.has_key?(filters, &1)
       ),
       do: {:ok, []},
       else:
         {:ok,
          Ritmica.Visits.Relations.rows(
            Repo.all(q, opts),
            :reservations,
            {:location, branch.id},
            :reservation,
            & &1.reservation.id
          )}
  end

  def get(actor, org, branch, id) do
    Access.run(actor, org, :book, fn member ->
      with {:ok, _} <- Access.branch(member, branch),
           {:ok, row} <-
             Access.found(
               Repo.one(from(r in active(), where: r.id == ^id and r.branch_id == ^branch))
             ),
           true <- Scope.performer_allowed?(member, row.performer_id),
           do: {:ok, row},
           else: (_ -> {:error, :not_found})
    end)
  end
end
