defmodule Ritmica.Scheduling.BookingScope do
  @moduledoc false

  import Ecto.Query

  alias Ritmica.{Access, Repo}
  alias Ritmica.Access.Forms
  alias Ritmica.Scheduling.{Booking, Offers, PersonalSlots, Scope, Session}

  def lock_booking(scope, org, id) do
    with {:ok, booking} <- scoped_booking(scope, org, id) do
      Access.found(
        Repo.one(from(b in Booking, where: b.id == ^booking.id, lock: "FOR NO KEY UPDATE"))
      )
    end
  end

  defp scoped_booking(%Access{} = member, _, id), do: Ritmica.VisitFacts.note_target(member, id)

  defp scoped_booking({:customer, _} = scope, org, id) do
    with {:ok, booking} <- Access.found(Repo.get_by(Booking, organization_id: org, id: id)),
         {:ok, _} <- Scope.customer(scope, org, booking.customer_id) do
      {:ok, booking}
    end
  end

  def replay(:guest, _, ids), do: {:ok, ids}

  def replay(%Access{organization_id: org} = member, org, ids) do
    visible =
      Repo.all(
        from(b in Ritmica.VisitFacts.scoped_bookings(member), where: b.id in ^ids, select: b.id)
      )

    verify_replay(member.account_id, ids, visible)
  end

  def replay({:customer, account} = scope, org, ids) when is_integer(account) do
    rows =
      Repo.all(
        from(b in Booking,
          where: b.organization_id == ^org and b.id in ^ids,
          select: {b.id, b.customer_id}
        )
      )

    customers = Enum.uniq(Enum.map(rows, &elem(&1, 1)))
    locked = Scope.lock_linked(scope, org, customers)

    if length(locked) == length(customers) do
      verify_replay(account, ids, Enum.map(rows, &elem(&1, 0)))
    else
      {:error, :not_found}
    end
  end

  def replay(_, _, _), do: {:error, :not_found}

  defp verify_replay(account, ids, visible) do
    if MapSet.new(ids) == MapSet.new(visible) do
      Ritmica.Visits.Relations.rows(
        Enum.uniq(ids),
        :replayed_visits,
        {:account, account},
        :booking,
        &Function.identity/1
      )

      {:ok, ids}
    else
      {:error, :not_found}
    end
  end

  def admission(%Access{}, _), do: :ok

  def admission(:guest, org) do
    with :ok <- Scope.allow_public(org),
         false <- Forms.required?(org) do
      :ok
    else
      true -> {:error, :contact_required}
      error -> error
    end
  end

  def admission(_, org), do: Scope.allow_public(org)

  def lock_resources(scope, org, requests, original \\ nil) do
    branch_ids = Enum.map(requests, & &1.branch_id) ++ original_value(original, :branch_id)

    session_ids =
      Enum.flat_map(requests, &optional_id(&1, :session_id)) ++
        original_value(original, :session_id)

    with {:ok, branches} <-
           lock_branches(scope, org, branch_ids, Enum.map(requests, & &1.branch_id)) do
      performers = candidate_performers(branches, requests, scope)
      personal_ids = PersonalSlots.matching_ids(branches, performers)
      # Lock selected sessions in the same order whether they came from the calendar or a series.
      sessions = Map.new(Session.lock_many(org, session_ids ++ personal_ids), &{&1.id, &1})
      ids = Map.values(performers) |> List.flatten()

      if Ritmica.RelationRead.enabled?(:v) do
        by_location =
          Enum.group_by(performers, fn {request, _} -> request.branch_id end, &elem(&1, 1))

        Ritmica.Visits.Relations.dependencies(
          :candidate_staff,
          Enum.map(Map.keys(branches), &{:location, &1}),
          :performer,
          fn id ->
            Map.get(by_location, id, []) |> List.flatten() |> Enum.uniq()
          end
        )

        Ritmica.Visits.Relations.dependencies(
          :locked_classes,
          [{:company, org}],
          :session,
          fn _ -> Map.keys(sessions) end
        )
      end

      Scope.lock_performers(org, ids ++ original_value(original, :performer_id), :write)

      {:ok,
       %{
         branches: branches,
         sessions: sessions,
         personal_slots: PersonalSlots.by_time(Map.take(sessions, personal_ids)),
         performers: performers,
         now: DateTime.utc_now()
       }}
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

  defp lock_branches(scope, org, ids, destinations) do
    ids
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce_while({:ok, %{}}, fn id, {:ok, branches} ->
      lock_scope =
        if match?({:customer, _}, scope) and id not in destinations, do: :system, else: scope

      case Scope.branch(lock_scope, org, id) do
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

  def identity(%Access{account_id: id}), do: {:staff, id}
  def identity(:guest), do: {:guest, nil}
  def identity({:customer, _} = identity), do: identity

  def with_revision(payload, nil), do: payload
  def with_revision(payload, revision), do: {payload, revision}

  def check_revision(_, nil), do: :ok
  def check_revision(%Booking{revision: revision}, revision), do: :ok
  def check_revision(booking, _), do: {:error, {:stale, booking.revision}}
end
