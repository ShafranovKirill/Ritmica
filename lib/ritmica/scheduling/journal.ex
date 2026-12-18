defmodule Ritmica.Scheduling.Journal do
  @moduledoc "Staff journal, booking details and history scoped by current grants."
  import Ecto.Query

  alias Ritmica.{Access, OrganizationStorage, Repo}
  alias Ritmica.Scheduling.Directory.Performer
  alias Ritmica.Customers
  alias Ritmica.Customers.Customer
  alias Ritmica.Identity.Account
  alias Ritmica.Identity.Membership
  alias Ritmica.Payments.{Attempt, Balance, CertificateEntry, Refund, Share, ShiftItem, Visit}
  alias Ritmica.Scheduling.{Booking, BookingTransition, Calendar, Event, Scope, Session}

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
    with_payment_access(actor, org, fn _, _ -> {:ok, true} end) == {:ok, true}
  end

  def booking_due(actor, org, id) do
    with_payment_access(actor, org, fn opts, member ->
      with {:ok, booking} <- note_target(member, id, opts),
           do: {:ok, Balance.current(booking, opts)}
    end)
  end

  def performers(actor, org, branch_id, scope \\ :active) do
    with_storage(actor, org, fn opts, member ->
      with {:ok, branch} <- Access.branch(member, branch_id, opts),
           do: {:ok, branch_performers(member, branch.id, scope, opts)}
    end)
  end

  def free_windows(actor, org, branch_id, day, days, filters) when days in [1, 7] do
    with_storage(actor, org, fn opts, member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id, :read, opts) do
        ids = filters[:performer_ids] || List.wrap(filters[:performer_id])

        people =
          member
          |> branch_performers(branch.id, :active, opts)
          |> Enum.filter(&(ids == [] or &1.id in ids))

        dates = Date.range(day, Date.add(day, days - 1))

        schedule = Calendar.schedule_windows(branch, Enum.map(people, & &1.id), dates)

        {:ok,
         %{
           people: people,
           windows: intervals(schedule, :free),
           working_windows: intervals(schedule, :working),
           breaks: intervals(schedule, :breaks)
         }}
      end
    end)
  end

  defp intervals(schedule, kind) do
    for {{id, _}, windows} <- schedule, {from, to} <- Map.fetch!(windows, kind) do
      %{
        performer_id: id,
        from: DateTime.from_unix!(from, :microsecond),
        to: DateTime.from_unix!(to, :microsecond)
      }
    end
  end

  defp branch_performers(member, branch_id, scope, opts) do
    query =
      from(p in Scope.performers(member),
        join: a in "performer_branches",
        on: a.performer_id == p.id and a.organization_id == p.organization_id,
        where: a.branch_id == ^branch_id,
        order_by: [p.name, p.id],
        select: %{
          id: p.id,
          name: p.name,
          position: p.position,
          specialization: p.specialization,
          active: a.active and is_nil(p.dismissed_at),
          thumbnail_data: p.thumbnail_data
        }
      )

    query =
      if scope == :history,
        do: query,
        else: where(query, [p, a], a.active == true and is_nil(p.dismissed_at))

    Repo.all(query, opts)
  end

  defp with_storage(actor, org, fun) do
    Ritmica.Access.for_account(actor, org, :journal, fn context, member ->
      fun.([prefix: OrganizationStorage.prefix(context)], member)
    end)
  end

  defp with_payment_access(actor, org, fun) do
    Ritmica.Access.for_account_in_block(actor, org, :journal, :payments, fn context, member ->
      if member.role == :owner or (member.role == :admin and member.refund_payments),
        do: fun.([prefix: OrganizationStorage.prefix(context)], member),
        else: {:error, :forbidden}
    end)
  end

  defp read_bookings(actor, org, %{payment_status: _}, fun),
    do: with_payment_access(actor, org, fun)

  defp read_bookings(actor, org, _, fun), do: with_storage(actor, org, fun)

  defp book_rows(actor, org, branch_id, day, view, filters, page) do
    read_bookings(actor, org, filters, fn opts, member ->
      with {:ok, branch} <- Access.branch(member, branch_id, opts),
           {:ok, filters} <- validate_filters(filters) do
        {from, to} = window(day, branch, view, filters)
        contacts? = Access.contacts?(member)

        query =
          member
          |> scoped_bookings()
          |> where([b], b.branch_id == ^branch.id and b.starts_at < ^to and b.ends_at > ^from)
          |> current_grid_rows(view, filters)
          |> filter(filters)
          |> page_query(page)

        visible_customers = from(c in Ritmica.Customers.scoped_customers(member), select: c.id)

        cards =
          Repo.all(
            from([b, s] in query,
              join: c in Customer,
              on: c.id == b.customer_id and c.organization_id == b.organization_id,
              join: p in Performer,
              on: p.id == coalesce(s.performer_id, b.performer_id),
              left_join: service in Ritmica.Scheduling.Directory.Service,
              on: service.id == b.service_id and service.organization_id == b.organization_id,
              left_join: space in Ritmica.Scheduling.Directory.Space,
              on: space.id == coalesce(s.space_id, b.space_id),
              order_by: [b.starts_at, b.id],
              select:
                {b,
                 %{
                   id: c.id,
                   name: c.name,
                   phone: c.phone,
                   branch_id: c.branch_id,
                   card?: c.id in subquery(visible_customers)
                 },
                 %{
                   id: p.id,
                   name: p.name,
                   schedule_color: fragment("to_jsonb(?) ->> 'schedule_color'", p)
                 }, fragment("to_jsonb(?) ->> 'schedule_color'", service),
                 struct(space, [
                   :id,
                   :branch_id,
                   :organization_id,
                   :name,
                   :color,
                   :capacity,
                   :mode,
                   :archived_at
                 ])}
            ),
            opts
          )
          |> Enum.map(fn {booking, customer, performer, service_color, space} ->
            customer = if contacts?, do: customer, else: Map.delete(customer, :phone)

            %{
              booking: %{booking | space: space, room: room_name(space)},
              editor_color: booking.editor_fields["color"],
              service_color: service_color,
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

  defp room_name(nil), do: "Не указано"
  defp room_name(space), do: space.name

  def sessions(actor, org, branch_id, %Date{} = day, view, filters \\ %{})
      when view in [:day, :week, :list] do
    with_storage(actor, org, fn opts, member ->
      with {:ok, branch} <- Access.branch(member, branch_id, opts),
           {:ok, filters} <- validate_session_filters(filters) do
        {from, to} = window(day, branch, view, filters)
        performers = from(p in Scope.performers(member), select: p.id)

        query =
          from(s in Session,
            as: :journal_session,
            where:
              s.organization_id == ^org and s.branch_id == ^branch.id and
                s.starts_at < ^to and s.ends_at > ^from and s.performer_id in subquery(performers)
          )

        query =
          Enum.reduce(filters, query, fn
            {:category_id, id}, q ->
              by_category(q, id)

            {:days, _}, q ->
              q

            {:series_kind, kind}, q ->
              ids =
                from(series in Ritmica.Scheduling.Series,
                  where: series.kind == ^kind,
                  select: series.id
                )

              from(s in q, where: s.series_id in subquery(ids))

            {:performer_ids, ids}, q ->
              from(s in q, where: s.performer_id in ^ids)

            {:exclude_closing, true}, q ->
              where(
                q,
                not exists(
                  from(i in ShiftItem, where: i.session_id == parent_as(:journal_session).id)
                )
              )

            {field, value}, q ->
              from(s in q, where: field(s, ^field) == ^value)
          end)

        {:ok,
         Repo.all(
           from([s, seat] in exclude(Session.with_seat_count(query), :select),
             join: p in Performer,
             on: p.id == s.performer_id,
             join: service in Ritmica.Scheduling.Directory.Service,
             on: service.id == s.service_id,
             join: series in Ritmica.Scheduling.Series,
             on: series.id == s.series_id,
             left_join: space in Ritmica.Scheduling.Directory.Space,
             on: space.id == s.space_id,
             group_by: [p.id, service.id, series.id, space.id],
             select: %{
               session: s,
               space:
                 struct(space, [
                   :id,
                   :branch_id,
                   :organization_id,
                   :name,
                   :color,
                   :capacity,
                   :mode,
                   :archived_at
                 ]),
               series_kind: series.kind,
               remaining: s.capacity - coalesce(sum(seat.seats), 0),
               trainer: p.name,
               service: service.name
             }
           ),
           opts
         )
         |> Enum.map(fn %{session: session, space: space} = row ->
           %{row | session: %{session | room: room_name(space), space: space}}
         end)}
      end
    end)
  end

  @doc false
  def session_participants(member, session_id) do
    visible_customers = from(c in Ritmica.Customers.scoped_customers(member), select: c.id)

    rows =
      Repo.all(
        from([b, _] in scoped_bookings(member),
          join: c in Customer,
          on: c.id == b.customer_id and c.organization_id == b.organization_id,
          where: b.session_id == ^session_id,
          order_by: b.id,
          select: %{
            booking: b,
            name: c.name,
            branch_id: c.branch_id,
            card?: c.id in subquery(visible_customers)
          }
        )
      )

    if rows != [] && member.role in [:owner, :admin] &&
         Ritmica.Permissions.available?(member, :finance) do
      money? = Ritmica.Blocks.enabled?(member.organization_id, :payments)
      benefits? = Ritmica.Blocks.enabled?(member.organization_id, :passes_and_gift_cards)
      if money? || benefits?, do: with_participant_payments(rows, money?, benefits?), else: rows
    else
      rows
    end
  end

  defp with_participant_payments(rows, money?, benefits?) do
    ids = Enum.map(rows, & &1.booking.id)
    pass_states = Balance.covering_pass_statuses()

    payments =
      Repo.all(
        from(s in Share,
          join: a in Attempt,
          on: a.id == s.attempt_id and a.organization_id == s.organization_id,
          left_join: r in Refund,
          on:
            r.attempt_id == a.id and r.organization_id == a.organization_id and
              r.status == :succeeded and (r.share_id == s.id or is_nil(r.share_id)),
          where: s.booking_id in ^ids and s.active,
          group_by: [s.id, a.id],
          select:
            {s.booking_id,
             {s, a.kind, a.status, type(coalesce(sum(r.amount_minor), 0), :integer)}}
        )
      )
      |> Map.new()

    passes =
      Repo.all(
        from(v in Visit,
          where: v.booking_id in ^ids and v.status in ^pass_states,
          select: {v.booking_id, v.status}
        )
      )
      |> Map.new()

    used_credit =
      from(e in CertificateEntry,
        where: e.booking_id in ^ids,
        group_by: [e.booking_id, e.certificate_id],
        having: sum(e.delta_minor) < 0,
        select: %{booking_id: e.booking_id, amount: 0 - sum(e.delta_minor)}
      )

    credits =
      Repo.all(
        from(e in subquery(used_credit),
          group_by: e.booking_id,
          select: {e.booking_id, type(sum(e.amount), :integer)}
        )
      )
      |> Map.new()

    Enum.map(rows, fn %{booking: booking} = row ->
      payment = payments[booking.id]
      pass = passes[booking.id]
      credit = Map.get(credits, booking.id, 0)

      Map.put(
        row,
        :payment,
        participant_payment(booking, payment, pass, credit, money?, benefits?)
      )
    end)
  end

  defp participant_payment(booking, payment, pass, credit, money?, benefits?) do
    {kind, status, paid, refund} =
      case payment do
        {share, kind, status, refunded} ->
          received = Balance.received(share, status)
          refund = min(received, refunded)
          {kind, status, received - refund, refund}

        nil ->
          {nil, nil, 0, 0}
      end

    actual_money? = paid > 0 || refund > 0 || status in [:pending, :review]

    methods =
      []
      |> then(&if(benefits? && pass, do: [:pass | &1], else: &1))
      |> then(&if(benefits? && credit > 0, do: [:certificate | &1], else: &1))
      |> then(
        &if(money? && actual_money? && kind in [:cash, :reserve, :link],
          do: [kind | &1],
          else: &1
        )
      )

    due = max(0, booking.price_minor - paid - credit)

    state =
      cond do
        booking.price_minor == 0 -> :free
        !money? && actual_money? -> nil
        !benefits? && (pass || credit > 0) -> nil
        refund > 0 && paid == 0 -> :refunded
        refund > 0 -> :refund_partial
        pass || due == 0 -> :paid
        paid > 0 || credit > 0 -> :partial
        status == :review -> :review
        booking.payment_hold || status == :pending -> :pending
        booking.status in Balance.payable_statuses() -> :unpaid
        true -> nil
      end

    if state || methods != [], do: %{state: state, methods: methods}
  end

  # A pre-v18 booking may still reference the original card from another branch.
  defp local_history(member, id) do
    from([b, _] in scoped_bookings(member),
      join: source in Customer,
      on: source.id == b.customer_id and source.organization_id == b.organization_id,
      join: local in Customer,
      on:
        local.organization_id == b.organization_id and local.person_id == source.person_id and
          local.branch_id == b.branch_id,
      where: local.id == ^id
    )
  end

  def customer_history(actor, org, customer_id) when is_integer(customer_id) do
    with_storage(actor, org, fn opts, member ->
      {:ok,
       Repo.all(
         from([b, _] in local_history(member, customer_id),
           order_by: [desc: b.starts_at, desc: b.id]
         ),
         opts
       )}
    end)
  end

  def customer_visits(actor, org, customer_id, before_id) do
    with_storage(actor, org, fn opts, member ->
      with {:ok, _} <-
             Access.found(Repo.get(Customers.scoped_customers(member), customer_id, opts)) do
        rows =
          Repo.all(
            from([b, s] in local_history(member, customer_id),
              join: p in Performer,
              on: p.id == coalesce(s.performer_id, b.performer_id),
              join: branch in subquery(Ritmica.Organizations.Directory.branch_directory()),
              on: branch.id == b.branch_id,
              left_join: space in Ritmica.Scheduling.Directory.Space,
              on:
                space.id == coalesce(s.space_id, b.space_id) and
                  space.branch_id == b.branch_id and space.organization_id == b.organization_id,
              where: b.id < ^before_id,
              order_by: [desc: b.id],
              limit: 31,
              select: %{
                booking: b,
                performer: p.name,
                performer_id: p.id,
                zone: branch.time_zone,
                branch: branch.name,
                space: space.name
              }
            ),
            opts
          )

        {:ok, %{rows: Enum.take(rows, 30), more?: length(rows) > 30}}
      end
    end)
  end

  def own_history({:customer, account_id} = scope, org, customer_id)
      when is_integer(account_id) do
    OrganizationStorage.run(org, fn ->
      with {:ok, _} <- Scope.customer(scope, org, customer_id) do
        query =
          from(b in Booking,
            join: branch in subquery(Ritmica.Organizations.Directory.branch_directory()),
            on: branch.id == b.branch_id and branch.organization_id == b.organization_id,
            left_join: s in Session,
            on: s.id == b.session_id,
            left_join: series in Ritmica.Scheduling.Series,
            on: series.id == s.series_id,
            where:
              b.organization_id == ^org and
                b.customer_id in subquery(Customers.person_ids(org, customer_id)),
            left_join: visit in Visit,
            on: visit.booking_id == b.id and visit.organization_id == b.organization_id,
            order_by: [desc: b.starts_at, desc: b.id],
            select:
              {b, coalesce(s.performer_id, b.performer_id), branch.name, branch.time_zone,
               visit.status, series.kind}
          )

        now = DateTime.utc_now()

        {:ok,
         Enum.map(Repo.all(query), fn {b, performer, branch, zone, pass_status, kind} ->
           {cancel, reschedule} = BookingTransition.customer_change_options(b, now)

           Map.take(b, [
             :id,
             :branch_id,
             :service_id,
             :session_id,
             :seats,
             :status,
             :starts_at,
             :ends_at,
             :price_minor,
             :currency,
             :rescheduled_from_id
           ])
           |> Map.merge(%{
             session_id: if(kind == :personal, do: nil, else: b.session_id),
             series_kind: kind,
             performer_id: performer,
             branch_name: branch,
             time_zone: zone,
             change_deadline:
               DateTime.add(
                 b.starts_at,
                 -(b.terms["policy"]["cancellation_notice_minutes"] || 0),
                 :minute
               ),
             can_cancel: cancel,
             can_reschedule: reschedule,
             pass_status: pass_status,
             payment_reference: pending_payment(b),
             payment_hold: b.payment_hold
           })
           |> Map.put(:service_name, b.terms["service_name"])
         end)}
      end
    end)
  end

  defp pending_payment(%{payment_hold: true, organization_id: org, id: id}) do
    case Ritmica.Payments.public_result(org, [id]) do
      {:ok, %{payment_reference: reference}} -> reference
      _ -> nil
    end
  end

  defp pending_payment(_), do: nil

  def booking_history(actor, org, booking_id, request \\ :all) do
    with_storage(actor, org, fn opts, member ->
      with {:ok, booking} <- note_target(member, booking_id, opts),
           do: history_events(member, [booking.id], opts, request)
    end)
  end

  def editor_history(actor, org, booking_id, request \\ :all) do
    with_storage(actor, org, fn opts, member ->
      with {:ok, booking} <- note_target(member, booking_id, opts) do
        history_events(
          member,
          predecessor_ids(member, booking, [booking.id], opts),
          opts,
          request
        )
      end
    end)
  end

  defp predecessor_ids(_member, %{rescheduled_from_id: nil}, ids, _opts), do: ids

  defp predecessor_ids(member, %{rescheduled_from_id: previous}, ids, opts) do
    case note_target(member, previous, opts) do
      {:ok, booking} -> predecessor_ids(member, booking, [previous | ids], opts)
      {:error, :not_found} -> ids
    end
  end

  defp history_events(member, ids, opts, request) do
    query =
      from(e in Event,
        left_join: a in Account,
        prefix: "public",
        on: a.id == e.history_actor_id,
        left_join: related in subquery(from(b in scoped_bookings(member), select: %{id: b.id})),
        on: related.id == e.related_booking_id,
        where: e.organization_id == ^member.organization_id and e.booking_id in ^ids,
        select_merge: %{actor_name: a.name, related_booking_id: related.id}
      )

    visible = fn events ->
      if member.role == :owner or member.refund_payments,
        do: events,
        else: Enum.map(events, &%{&1 | refund_id: nil, refund_amount_minor: nil})
    end

    case request do
      :all ->
        {:ok, visible.(Repo.all(order_by(query, [e], e.id), opts))}

      {:page, page} ->
        result = Ritmica.ListPage.read(order_by(query, [e], desc: e.id), page, opts)
        {:ok, Map.update!(result, :rows, visible)}
    end
  end

  @doc false
  def note_target(member, id, opts \\ [])

  def note_target(member, id, opts) when is_integer(id),
    do: Access.found(Repo.one(from(b in scoped_bookings(member), where: b.id == ^id), opts))

  def note_target(_, _, _), do: {:error, :not_found}

  @doc false
  def benefit_booking_branches(member, entries) do
    ids = for %{booking_id: id} <- entries, is_integer(id), do: id

    member
    |> scoped_bookings()
    |> where([b], b.id in ^ids)
    |> select([b], {b.id, b.branch_id})
    |> Repo.all()
    |> Map.new()
  end

  @doc false
  def scoped_bookings(%Membership{} = member) do
    branches = from(b in Access.branches(member), select: b.id)

    query =
      from(b in Booking,
        left_join: s in Session,
        on: s.id == b.session_id,
        where: b.organization_id == ^member.organization_id and b.branch_id in subquery(branches)
      )

    if Ritmica.Permissions.own_only?(member) do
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
    {exclude_closing, selection} = Map.pop(filters, :exclude_closing)

    with true <- exclude_closing in [nil, true],
         true <-
           Map.keys(selection) --
             [:performer_id, :performer_ids, :service_id, :category_id, :days, :series_kind] ==
             [],
         {:ok, _} <- validate_filters(selection) do
      {:ok, if(exclude_closing, do: filters, else: selection)}
    else
      _ -> {:error, :invalid_filters}
    end
  end

  defp validate_session_filters(_), do: {:error, :invalid_filters}

  defp validate_filters(filters) when is_map(filters) do
    valid =
      Enum.all?(filters, fn
        {:performer_ids, ids} ->
          is_list(ids) and length(ids) in 1..100 and Enum.all?(ids, &is_integer/1)

        {:attendance, attendance} ->
          attendance in [:waiting, :acknowledged, :arrived]

        {flag, true} when flag in [:payment_hold, :personal_only] ->
          true

        {:payment_status, status} ->
          status in [:paid, :pending, :unpaid]

        {:status, status} ->
          status in Booking.statuses()

        {:series_kind, kind} ->
          kind in [:group, :personal]

        {:days, days} ->
          is_integer(days) and days in 1..366

        {field, id}
        when field in [:performer_id, :service_id, :category_id, :customer_id, :session_id] ->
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

  # A reschedule keeps the old row for history and points its successor back to it.
  # Only the successor occupies the grid. The list and cancellation filter retain both histories.
  defp current_grid_rows(query, :list, _), do: query
  defp current_grid_rows(query, _, %{status: :cancelled}), do: query

  defp current_grid_rows(query, _, _) do
    from(b in query,
      left_join: successor in Booking,
      on: successor.rescheduled_from_id == b.id,
      where: is_nil(successor.id)
    )
  end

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

      {:personal_only, true}, q ->
        individual =
          from(s in Ritmica.Scheduling.Directory.Service,
            where: s.service_type == "individual",
            select: s.id
          )

        from(b in q, where: b.service_id in subquery(individual))

      {:performer_ids, ids}, q ->
        from([b, s] in q, where: coalesce(s.performer_id, b.performer_id) in ^ids)

      {:category_id, id}, q ->
        by_category(q, id)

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

  defp by_category(query, category) do
    ids =
      from(s in Ritmica.Scheduling.Directory.Service,
        where: s.category_id == ^category,
        select: s.id
      )

    from(entry in query, where: entry.service_id in subquery(ids))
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
        where:
          v.booking_id == parent_as(:journal_booking).id and
            v.status in ^Balance.covering_pass_statuses(),
        select: 1
      )

    certificate =
      from(e in CertificateEntry,
        where: e.booking_id == parent_as(:journal_booking).id,
        having:
          sum(e.delta_minor) < 0 and
            0 - sum(e.delta_minor) >= parent_as(:journal_booking).price_minor,
        select: 1
      )

    covered =
      dynamic(
        [b],
        (b.status != :cancelled and b.price_minor == 0) or exists(subquery(received)) or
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
            b.status in ^Balance.payable_statuses() and not (^covered) and not (^pending)
          )
        )
    end
  end
end
