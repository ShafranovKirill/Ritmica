defmodule Ritmica.Scheduling.Journal do
  @moduledoc "Staff journal, booking details and history scoped by current grants."
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Customers.Customer
  alias Ritmica.Identity.Membership
  alias Ritmica.Scheduling.{Booking, Calendar, Event, Scope, Session}

  def list(actor, org, branch_id, %Date{} = day, view, filters \\ %{})
      when view in [:day, :week, :list] do
    Access.run(actor, org, :member, fn member ->
      with {:ok, branch} <- Access.branch(member, branch_id),
           {:ok, filters} <- validate_filters(filters) do
        {from, to} = window(day, branch, view, filters)
        contacts? = Access.contacts?(member)

        query =
          member
          |> scoped_bookings()
          |> where([b], b.branch_id == ^branch.id and b.starts_at < ^to and b.ends_at > ^from)
          |> filter(filters)

        cards =
          Repo.all(
            from([b, s] in query,
              join: c in Customer,
              on: c.id == b.customer_id and c.organization_id == b.organization_id,
              join: p in Performer,
              on: p.id == coalesce(s.performer_id, b.performer_id),
              order_by: [b.starts_at, b.id],
              select: {b, %{id: c.id, name: c.name, phone: c.phone}, %{id: p.id, name: p.name}}
            )
          )
          |> Enum.map(fn {booking, customer, performer} ->
            customer = if contacts?, do: customer, else: Map.delete(customer, :phone)

            %{
              booking: booking,
              customer: customer,
              performer: performer,
              colors: %{
                status: booking.status,
                service: booking.service_id,
                performer: performer.id
              }
            }
          end)

        {:ok, cards}
      end
    end)
  end

  def sessions(actor, org, branch_id, %Date{} = day, view, filters \\ %{})
      when view in [:day, :week, :list] do
    Access.run(actor, org, :member, fn member ->
      with {:ok, branch} <- Access.branch(member, branch_id),
           {:ok, filters} <- validate_session_filters(filters) do
        {from, to} = window(day, branch, view, filters)
        performers = from(p in Scope.performers(member), select: p.id)

        query =
          from(s in Session,
            where:
              s.organization_id == ^org and s.branch_id == ^branch.id and
                s.starts_at < ^to and s.ends_at > ^from and s.performer_id in subquery(performers)
          )

        query =
          Enum.reduce(filters, query, fn
            {:days, _}, q -> q
            {field, value}, q -> from(s in q, where: field(s, ^field) == ^value)
          end)

        {:ok,
         for(
           {session, taken} <- Repo.all(Session.with_seat_count(query)),
           do: %{session: session, remaining: session.capacity - taken}
         )}
      end
    end)
  end

  def customer_history(actor, org, customer_id) when is_integer(customer_id) do
    Access.run(actor, org, :member, fn member ->
      {:ok,
       Repo.all(
         from([b, _] in scoped_bookings(member),
           where: b.customer_id == ^customer_id,
           order_by: [desc: b.starts_at, desc: b.id]
         )
       )}
    end)
  end

  def own_history({:customer, account_id} = scope, org, customer_id)
      when is_integer(account_id) do
    Repo.transact(fn ->
      with {:ok, _} <- Scope.customer(scope, org, customer_id) do
        query =
          from(b in Booking,
            left_join: s in Session,
            on: s.id == b.session_id,
            where: b.organization_id == ^org and b.customer_id == ^customer_id,
            order_by: [desc: b.starts_at, desc: b.id],
            select: {b, coalesce(s.performer_id, b.performer_id)}
          )

        {:ok,
         Enum.map(Repo.all(query), fn {b, p} ->
           Map.take(b, [
             :id,
             :branch_id,
             :service_id,
             :session_id,
             :status,
             :starts_at,
             :ends_at,
             :price_minor,
             :currency,
             :rescheduled_from_id
           ])
           |> Map.put(:performer_id, p)
           |> Map.put(:service_name, b.terms["service_name"])
         end)}
      end
    end)
  end

  def booking_history(actor, org, booking_id) do
    Access.run(actor, org, :member, fn member ->
      with {:ok, booking} <- note_target(member, booking_id) do
        {:ok,
         Repo.all(
           from(e in Event,
             where: e.organization_id == ^org and e.booking_id == ^booking.id,
             order_by: e.id
           )
         )}
      end
    end)
  end

  @doc false
  def note_target(member, id) when is_integer(id),
    do: Access.found(Repo.one(from(b in scoped_bookings(member), where: b.id == ^id)))

  def note_target(_, _), do: {:error, :not_found}

  @doc false
  def scoped_bookings(%Membership{} = member) do
    branches = from(b in Access.branches(member), select: b.id)

    query =
      from(b in Booking,
        left_join: s in Session,
        on: s.id == b.session_id,
        where: b.organization_id == ^member.organization_id and b.branch_id in subquery(branches)
      )

    if member.role == :performer do
      performers = from(p in Scope.performers(member), select: p.id)

      from([b, s] in query,
        where: coalesce(s.performer_id, b.performer_id) in subquery(performers)
      )
    else
      query
    end
  end

  defp window(day, branch, view, filters) do
    days =
      case view do
        :day -> 1
        :week -> 7
        :list -> Map.get(filters, :days, 1)
      end

    {from, _} = Calendar.bounds(day, branch)
    {to, _} = Calendar.bounds(Date.add(day, days), branch)
    {from, to}
  end

  defp validate_session_filters(filters) when is_map(filters) do
    if Map.keys(filters) -- [:performer_id, :service_id, :days] == [],
      do: validate_filters(filters),
      else: {:error, :invalid_filters}
  end

  defp validate_session_filters(_), do: {:error, :invalid_filters}

  defp validate_filters(filters) when is_map(filters) do
    valid =
      Enum.all?(filters, fn
        {:status, status} ->
          status in Booking.statuses()

        {:days, days} ->
          is_integer(days) and days in 1..366

        {field, id} when field in [:performer_id, :service_id, :customer_id, :session_id] ->
          is_integer(id)

        _ ->
          false
      end)

    if valid, do: {:ok, filters}, else: {:error, :invalid_filters}
  end

  defp validate_filters(_), do: {:error, :invalid_filters}

  defp filter(query, filters) do
    Enum.reduce(filters, query, fn
      {:days, _}, q ->
        q

      {:performer_id, id}, q ->
        from([b, s] in q, where: coalesce(s.performer_id, b.performer_id) == ^id)

      {field, value}, q ->
        from(b in q, where: field(b, ^field) == ^value)
    end)
  end
end
