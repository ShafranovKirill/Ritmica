defmodule Ritmica.Scheduling.Journal do
  @moduledoc "Staff journal, booking details and history scoped by current grants."
  import Ecto.Query
  require Ritmica.VisitFacts

  alias Ritmica.{Access, OrganizationStorage, Repo}
  alias Ritmica.Scheduling.Directory.Performer
  alias Ritmica.Customers
  alias Ritmica.Scheduling.Directory.Customer
  alias Ritmica.Scheduling.Directory.Author, as: Account
  defdelegate note_target(member, id, opts \\ []), to: Ritmica.VisitFacts
  defdelegate benefit_booking_branches(member, entries), to: Ritmica.VisitFacts
  defdelegate scoped_bookings(member), to: Ritmica.VisitFacts
  alias Ritmica.Payments.ShiftItem
  alias Ritmica.Payments
  alias Ritmica.Scheduling.{Booking, BookingTransition, Calendar, Event, Scope, Session}

  @doc "Reads one journal period under fresh grants. Only display data leaves the transaction."
  def period(
        %Access{} = member,
        blocks,
        branch,
        %Date{} = day,
        view,
        %{
          filters: filters,
          windows: windows,
          spaces: spaces,
          space_ids: ids,
          statuses: statuses,
          page: _,
          sort: sort
        } = request
      )
      when view in [:day, :week, :list] and is_boolean(windows) and is_boolean(spaces) and
             is_list(ids) and is_list(statuses) and sort in ["", "date", "service"] do
    with {:ok, filters} <- validate_filters(filters),
         true <-
           Enum.all?(
             statuses,
             &(&1 in ~w(confirmed waiting acknowledged arrived completed cancelled no_show payment_hold)a)
           ),
         true <-
           Map.keys(filters) --
             ~w(performer_id performer_ids service_id status attendance payment_hold payment_status personal_only)a ==
             [],
         true <-
           !Map.has_key?(filters, :payment_status) or
             (:payments in blocks and
                payment_reader?(member)) do
      read_period(member, blocks, branch, day, view, request)
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def period(_, _, _, _, _, _), do: {:error, :invalid_filters}

  defp read_period(member, blocks, branch, day, requested, request) do
    alias Ritmica.{Permissions, Spaces}
    org = member.organization_id
    filters = request.filters

    spaces =
      if request[:occupancy],
        do: [],
        else:
          Spaces.settings(org, branch.id,
            availability: true,
            include_archived: true,
            compatibility_only: true,
            skip_closures: not request.spaces
          )

    active = Enum.reject(spaces, & &1.archived_at)
    mode = request.spaces and member.role in [:owner, :admin] and length(active) > 1
    selected = for s <- active, length(active) > 1, to_string(s.id) in request.space_ids, do: s.id
    {left, right} = Calendar.bounds(day, branch)
    spans = if mode, do: Spaces.reservations(org, [branch.id], left, right), else: []

    space_state = %{
      spaces: spaces,
      spans: spans,
      left: left,
      right: right,
      mode: mode,
      selected: selected
    }

    view = if mode or member.role == :performer, do: :day, else: requested
    first = if view == :week, do: Date.beginning_of_week(day), else: day
    days = if view == :week, do: 7, else: 1
    dates = Date.range(first, Date.add(first, days - 1))
    scope = if member.role == :performer, do: :active, else: :history
    performers = branch_performers(member, branch.id, scope, [])
    ids = filters[:performer_ids] || List.wrap(filters[:performer_id])
    people = Enum.filter(performers, &(&1.active and (ids == [] or &1.id in ids)))

    {services, catalog_ready} =
      cond do
        request[:occupancy] ->
          {[], false}

        Permissions.available?(member, :catalog) ->
          Ritmica.Catalog.journal_catalog(member, branch)

        true ->
          {:ok, services} = Ritmica.Scheduling.Windows.services_for(member, branch)
          {services, false}
      end

    grid = view != :list and not mode and (member.role != :performer or request.windows)

    {schedule, manual} =
      period_schedule(branch, Enum.map(people, & &1.id), dates, grid, request.windows)

    calendar = %{
      people: people,
      windows: intervals(schedule, :free),
      working_windows: intervals(schedule, :working),
      breaks: intervals(schedule, :breaks)
    }

    confirmed = :confirmed in request.statuses

    groups =
      confirmed and :group_classes in blocks and Permissions.available?(member, :groups) and
        !filters[:personal_only] and !filters[:status] and !filters[:payment_status]

    personal =
      confirmed and branch.schedule_mode == :pro and member.role in [:owner, :admin] and
        (mode or Permissions.available?(member, :book)) and view != :list and not request.windows

    kinds = for {kind, true} <- [group: groups, personal: personal], do: kind
    sessions = period_sessions(member, branch, first, view, filters, kinds, mode)
    {groups, personal} = Enum.split_with(sessions, &(&1.series_kind == :group))
    groups = Enum.reject(groups, & &1.session.cancelled_at)
    now = DateTime.utc_now()

    personal =
      Enum.filter(
        personal,
        &Ritmica.Scheduling.JournalSync.visible_personal_window?(&1, branch, now, mode)
      )

    {:ok, reservations} =
      if confirmed,
        do:
          Ritmica.Scheduling.BookingReservations.period(member, branch, first, days, filters, []),
        else: {:ok, []}

    groups = Enum.filter(groups, &(selected == [] or &1.session.space_id in selected))

    reservations =
      Enum.filter(reservations, &(selected == [] or &1.reservation.space_id in selected))

    personal = Enum.filter(personal, &(selected == [] or &1.session.space_id in selected))

    {rows, groups, reservations, pagination} =
      period_rows(member, branch, first, view, request, selected, groups, reservations)

    {:ok,
     %{
       rows: rows,
       groups: groups,
       reservations: reservations,
       personal: personal,
       pagination: pagination,
       space_state: space_state,
       calendar: calendar,
       manual: manual,
       performers: performers,
       services: services,
       catalog_ready: catalog_ready,
       first: first,
       view: view
     }}
  end

  defp period_schedule(branch, ids, dates, true, _),
    do: Ritmica.Scheduling.AvailabilityRead.period(branch, ids, dates, :journal)

  defp period_schedule(branch, ids, dates, false, windows) do
    {left, _} = Calendar.bounds(dates.first, branch)
    {_, right} = Calendar.bounds(dates.last, branch)

    manual =
      if windows or branch.schedule_mode == :pro,
        do: Ritmica.Scheduling.Window.overlapping(branch, ids, {left, right}),
        else: []

    {%{}, manual}
  end

  defp period_sessions(_, _, _, _, _, [], _), do: []

  defp period_sessions(member, branch, first, view, filters, kinds, mode) do
    selection =
      Map.take(filters, [:performer_id, :performer_ids, :service_id]) |> Map.put(:kinds, kinds)

    selection =
      if :personal in kinds and not mode,
        do: Map.put(selection, :exclude_personal_closing, true),
        else: selection

    {:ok, sessions} = session_rows(member, branch, first, view, selection, [])
    sessions
  end

  defmacrop display_status(b, now) do
    quote do
      fragment(
        "CASE WHEN ? THEN 'payment_hold' WHEN ? NOT IN ('confirmed','completed') THEN ?::text WHEN ? THEN CASE WHEN ? = 'completed' THEN 'completed' ELSE 'arrived' END WHEN ? <= ? THEN 'no_show' WHEN ? = 'acknowledged' THEN 'acknowledged' ELSE 'waiting' END",
        unquote(b).payment_hold,
        unquote(b).status,
        unquote(b).status,
        Ritmica.VisitFacts.credited(unquote(b), unquote(now)),
        unquote(b).status,
        unquote(b).ends_at,
        unquote(now),
        unquote(b).attendance
      )
    end
  end

  defp period_rows(member, branch, first, view, request, spaces, groups, reservations) do
    query = booking_query(member, branch, first, view, request.filters)

    query =
      if spaces == [],
        do: query,
        else: where(query, [b, s], coalesce(s.space_id, b.space_id) in ^spaces)

    statuses = Enum.map(request.statuses, &to_string/1)

    query = where(query, [b], display_status(b, ^DateTime.utc_now()) in ^statuses)

    if view == :list do
      list_page(query, member, request, groups, reservations)
    else
      {:ok, rows} = read_cards(query, member, [], :display, nil)
      {rows, groups, reservations, nil}
    end
  end

  # Merge only ordering keys before loading the page. A group replaces its participants.
  defp list_page(query, member, request, groups, reservations) do
    sessions = Enum.map(groups, & &1.session.id)
    query = where(query, [b], is_nil(b.session_id) or b.session_id not in ^sessions)

    keys =
      Repo.all(
        from(b in query, select: {b.starts_at, b.id, fragment("?->>'service_name'", b.terms)})
      )

    entries =
      Enum.map(keys, fn {at, id, service} -> {at, id, :booking, service} end) ++
        Enum.map(groups, &{&1.session.starts_at, &1.session.id, :session, &1.service}) ++
        Enum.map(
          reservations,
          &{&1.reservation.starts_at, &1.reservation.id, :reservation, &1.service}
        )

    size = Ritmica.ListPage.size()
    pages = max(1, ceil(length(entries) / size))
    number = min(pages, Ritmica.ListPage.number(request.page))

    visible =
      entries
      |> Enum.sort_by(fn {at, id, kind, service} ->
        {if(request.sort == "service", do: String.downcase(service || "")),
         DateTime.to_unix(at, :microsecond), id, kind}
      end)
      |> Enum.slice((number - 1) * size, size)

    ids = for {_, id, :booking, _} <- visible, do: id

    rows =
      if ids == [] do
        []
      else
        {:ok, rows} =
          read_cards(where(query, [b], b.id in ^ids), member, [], :display, {size, nil})

        rows
      end

    order = Enum.map(visible, fn {_, id, kind, _} -> {kind, id} end)

    {rows, Enum.filter(groups, &({:session, &1.session.id} in order)),
     Enum.filter(reservations, &({:reservation, &1.reservation.id} in order)),
     %{number: number, pages: pages, order: order, sort: request.sort}}
  end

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
           do: {:ok, Payments.current_balance(booking, opts)}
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
    |> Ritmica.Visits.Relations.rows(:journal_staff, {:location, branch_id}, :performer)
  end

  defp with_storage(actor, org, fun) do
    Ritmica.Access.for_account(actor, org, :journal, fn context, member ->
      fun.([prefix: OrganizationStorage.prefix(context)], member)
    end)
  end

  defp payment_reader?(member),
    do: member.role == :owner or (member.role == :admin and member.refund_payments)

  defp with_payment_access(actor, org, fun) do
    Ritmica.Access.for_account_in_block(actor, org, :journal, :payments, fn context, member ->
      if payment_reader?(member),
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
        query = booking_query(member, branch, day, view, filters)
        read_cards(query, member, opts, :full, page)
      end
    end)
  end

  defp booking_query(member, branch, day, view, filters) do
    {from, to} = window(day, branch, view, filters)

    member
    |> scoped_bookings()
    |> where([b], b.branch_id == ^branch.id and b.starts_at < ^to and b.ends_at > ^from)
    |> current_grid_rows(view, filters)
    |> filter(filters)
  end

  defp read_cards(query, member, opts, shape, page) do
    query = page_query(query, page)
    contacts? = shape == :full and Access.contacts?(member)

    fields =
      if shape == :full,
        do: Booking.__schema__(:fields),
        else:
          ~w(id branch_id service_id session_id performer_id space_id starts_at ends_at status payment_hold attendance attendance_changed_at revision)a

    customer_fields =
      if contacts?, do: [:id, :name, :branch_id, :phone], else: [:id, :name, :branch_id]

    can_open = shape == :full or Ritmica.Permissions.available?(member, :customers)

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
            {struct(b, ^fields), map(c, ^customer_fields),
             ^can_open and c.id in subquery(visible_customers),
             fragment("?->>'service_name'", b.terms), fragment("?->>'color'", b.editor_fields),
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
      |> Enum.map(fn {booking, customer, card, service_name, color, performer, service_color,
                      space} ->
        customer = Map.put(customer, :card?, card)

        booking =
          if shape == :full,
            do: booking,
            else: %{
              booking
              | terms: %{"service_name" => service_name},
                editor_fields: %{"color" => color}
            }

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

    if Ritmica.RelationRead.enabled?(:v) do
      Ritmica.Visits.Relations.rows(
        cards,
        :journal_bookings,
        {:account, member.account_id},
        :booking,
        & &1.booking.id
      )

      Ritmica.Visits.Relations.links(cards, :booking_customers, :customer, & &1.customer.id)
      Ritmica.Visits.Relations.links(cards, :booking_staff, :performer, & &1.performer.id)
      Ritmica.Visits.Relations.links(cards, :booking_services, :service, & &1.booking.service_id)

      Ritmica.Visits.Relations.links(
        cards,
        :booking_spaces,
        :space,
        &(&1.booking.space && &1.booking.space.id)
      )

      Ritmica.Visits.Relations.links(cards, :booking_sessions, :session, & &1.booking.session_id)
    end

    {:ok, cards}
  end

  defp room_name(nil), do: nil
  defp room_name(space), do: space.name

  def sessions(actor, org, branch_id, %Date{} = day, view, filters \\ %{})
      when view in [:day, :week, :list] do
    with_storage(actor, org, fn opts, member ->
      with {:ok, branch} <- Access.branch(member, branch_id, opts),
           {:ok, filters} <- validate_session_filters(filters) do
        session_rows(member, branch, day, view, filters, opts)
      end
    end)
  end

  defp session_rows(member, branch, day, view, filters, opts) do
    org = member.organization_id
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

        {:kinds, kinds}, q ->
          ids =
            from(series in Ritmica.Scheduling.Series,
              where: series.kind in ^kinds,
              select: series.id
            )

          where(q, [s], s.series_id in subquery(ids))

        {:exclude_personal_closing, true}, q ->
          groups =
            from(series in Ritmica.Scheduling.Series,
              where: series.kind == :group,
              select: series.id
            )

          where(
            q,
            [s],
            s.series_id in subquery(groups) or
              not exists(
                from(i in ShiftItem, where: i.session_id == parent_as(:journal_session).id)
              )
          )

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

      if money? || benefits?,
        do: Payments.with_participant_payments(rows, money?, benefits?),
        else: rows
    else
      rows
    end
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
             Customers.scoped_customer(member, customer_id, opts) do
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
            left_join: visit in subquery(Payments.visit_statuses()),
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
      if Ritmica.RelationRead.enabled?(:v) do
        for {id, rows} <- Enum.group_by(events, & &1.booking_id) do
          Ritmica.Visits.Relations.rows(rows, :booking_events, {:booking, id}, :event)
        end
      end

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
        Payments.payment_filter(q, value)

      {:attendance, value}, q ->
        from(b in q,
          where: display_status(b, ^DateTime.utc_now()) == ^to_string(value)
        )

      {:status, :no_show}, q ->
        from(b in q, where: display_status(b, ^DateTime.utc_now()) == "no_show")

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
end
