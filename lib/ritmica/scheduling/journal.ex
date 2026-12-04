defmodule Ritmica.Scheduling.Journal do
  @moduledoc "Staff journal, booking details and history scoped by current grants."
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Customers.Customer
  alias Ritmica.Identity.Membership
  alias Ritmica.Payments.{Attempt, CertificateEntry, Share, Visit}
  alias Ritmica.Scheduling.{Booking, Calendar, Event, Scope, Session}

  def list(actor, org, branch_id, %Date{} = day, view, filters \\ %{})
      when view in [:day, :week, :list] do
    book_rows(actor, org, branch_id, day, view, filters, nil)
  end

  def page(actor, org, branch_id, %Date{} = day, filters, limit, cursor)
      when is_integer(limit) and limit in 1..100 do
    with :ok <- validate_cursor(cursor),
         {:ok, rows} <- book_rows(actor, org, branch_id, day, :list, filters, {limit, cursor}) do
      entries = Enum.take(rows, limit)

      next =
        if length(rows) > limit do
          %{booking: booking} = List.last(entries)
          {booking.starts_at, booking.id}
        end

      {:ok, %{rows: entries, filters: filters, order: [:starts_at, :id], next: next}}
    end
  end

  def page(_, _, _, _, _, _, _), do: {:error, :invalid_filters}

  def payment_filter_available?(actor, org) do
    with_payment_access(actor, org, fn _member -> {:ok, true} end) == {:ok, true}
  end

  defp with_payment_access(actor, org, fun) do
    Access.run_in_block(actor, org, :member, :payments, fn member ->
      if member.role == :owner or (member.role == :admin and member.refund_payments),
        do: fun.(member),
        else: {:error, :forbidden}
    end)
  end

  defp read_bookings(actor, org, %{payment_status: _}, fun),
    do: with_payment_access(actor, org, fun)

  defp read_bookings(actor, org, _, fun), do: Access.run(actor, org, :member, fun)

  defp book_rows(actor, org, branch_id, day, view, filters, page) do
    read_bookings(actor, org, filters, fn member ->
      with {:ok, branch} <- Access.branch(member, branch_id),
           {:ok, filters} <- validate_filters(filters) do
        {from, to} = window(day, branch, view, filters)
        contacts? = Access.contacts?(member)

        query =
          member
          |> scoped_bookings()
          |> where([b], b.branch_id == ^branch.id and b.starts_at < ^to and b.ends_at > ^from)
          |> filter(filters)
          |> page_query(page)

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
            {:performer_ids, ids}, q -> from(s in q, where: s.performer_id in ^ids)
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
        events =
          Repo.all(
            from(e in Event,
              where: e.organization_id == ^org and e.booking_id == ^booking.id,
              order_by: e.id
            )
          )

        if member.role == :owner or member.refund_payments do
          {:ok, events}
        else
          {:ok, Enum.map(events, &%{&1 | refund_id: nil, refund_amount_minor: nil})}
        end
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
    if Map.keys(filters) -- [:performer_id, :performer_ids, :service_id, :days] == [],
      do: validate_filters(filters),
      else: {:error, :invalid_filters}
  end

  defp validate_session_filters(_), do: {:error, :invalid_filters}

  defp validate_filters(filters) when is_map(filters) do
    valid =
      Enum.all?(filters, fn
        {:performer_ids, ids} ->
          is_list(ids) and length(ids) in 1..100 and Enum.all?(ids, &is_integer/1)

        {:attendance, attendance} ->
          attendance in [:waiting, :acknowledged, :arrived]

        {:payment_status, status} ->
          status in [:paid, :pending, :unpaid]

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

  defp validate_cursor(nil), do: :ok

  defp validate_cursor({%DateTime{}, id})
       when is_integer(id) and id in 1..9_223_372_036_854_775_807, do: :ok

  defp validate_cursor(_), do: {:error, :invalid_filters}

  defp page_query(query, nil), do: query
  defp page_query(query, {limit, nil}), do: from(q in query, limit: ^(limit + 1))

  defp page_query(query, {limit, {time, id}}) do
    from(b in query,
      where: b.starts_at > ^time or (b.starts_at == ^time and b.id > ^id),
      limit: ^(limit + 1)
    )
  end

  defp filter(query, filters) do
    Enum.reduce(filters, query, fn
      {:days, _}, q ->
        q

      {:performer_ids, ids}, q ->
        from([b, s] in q, where: coalesce(s.performer_id, b.performer_id) in ^ids)

      {:payment_status, value}, q ->
        payment_filter(q, value)

      {:attendance, value}, q ->
        from(b in q,
          where: b.status == :confirmed and not b.payment_hold and b.attendance == ^value
        )

      {:performer_id, id}, q ->
        from([b, s] in q, where: coalesce(s.performer_id, b.performer_id) == ^id)

      {field, value}, q ->
        from(b in q, where: field(b, ^field) == ^value)
    end)
  end

  defp payment_filter(query, status) do
    query = from(b in query, as: :journal_booking)

    shares =
      from(s in Share,
        join: a in Attempt,
        on: a.id == s.attempt_id and a.organization_id == s.organization_id,
        where: s.active and s.booking_id == parent_as(:journal_booking).id
      )

    received = from([_, a] in shares, where: a.status == :succeeded, select: 1)
    processing = from([_, a] in shares, where: a.status in [:pending, :review], select: 1)

    pass =
      from(v in Visit,
        where: v.booking_id == parent_as(:journal_booking).id and v.status in [:reserved, :spent],
        select: 1
      )

    certificate =
      from(e in CertificateEntry,
        where: e.booking_id == parent_as(:journal_booking).id,
        having: 0 - sum(e.delta_minor) >= parent_as(:journal_booking).price_minor,
        select: 1
      )

    covered =
      dynamic(
        [b],
        b.price_minor == 0 or exists(subquery(received)) or
          exists(subquery(pass)) or exists(subquery(certificate))
      )

    pending = dynamic(exists(subquery(processing)))

    case status do
      :paid ->
        where(query, ^covered)

      :pending ->
        where(query, ^dynamic(not (^covered) and ^pending))

      :unpaid ->
        where(
          query,
          ^dynamic(
            [b],
            b.status in [:confirmed, :completed] and not (^covered) and not (^pending)
          )
        )
    end
  end
end
