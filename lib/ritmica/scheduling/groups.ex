defmodule Ritmica.Scheduling.Groups do
  @moduledoc "Staff projections and commands for class series and individual sessions."
  import Ecto.Query
  require Ritmica.Search

  alias Ritmica.{
    Access,
    Blocks,
    Bookings,
    Payments,
    Permissions,
    Repo
  }

  alias Ritmica.Scheduling.Directory.{Category, Performer, Service}
  alias Ritmica.Scheduling.Directory.Space
  alias Ritmica.Spaces
  alias Ritmica.Scheduling.Directory.Customer
  alias Ritmica.Command
  alias Ritmica.Scheduling.{Booking, Calendar, Journal, Scope, Series, SeriesCommands, Session}

  def upcoming(actor, org, branch_id, day, now) do
    Access.run_in_block(actor, org, :groups, :group_classes, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- Access.branch(member, branch_id) do
        {left, right} = Calendar.bounds(day, branch)
        from_time = if Calendar.before?(now, left), do: left, else: now

        sessions =
          from(s in Session,
            as: :session,
            where:
              s.organization_id == ^org and s.branch_id == ^branch_id and
                s.starts_at >= ^from_time and s.starts_at < ^right and is_nil(s.cancelled_at)
          )

        {:ok,
         Repo.all(
           from([s, seat] in exclude(Session.with_seat_count(sessions), :select),
             join: series in Series,
             on: series.id == s.series_id and series.kind == :group,
             join: trainer in Performer,
             on: trainer.id == s.performer_id,
             left_join: space in Space,
             on:
               space.id == s.space_id and space.organization_id == s.organization_id and
                 space.branch_id == s.branch_id,
             group_by: [series.id, trainer.id, space.id],
             select: %{
               id: s.id,
               starts_at: s.starts_at,
               course: series.name,
               room: space.name,
               trainer: trainer.name,
               trainer_id: trainer.id,
               capacity: s.capacity,
               booked: coalesce(sum(seat.seats), 0),
               closing?:
                 exists(
                   from(i in Ritmica.Payments.ShiftItem,
                     where: i.session_id == parent_as(:session).id
                   )
                 )
             }
           )
         )}
      end
    end)
  end

  def list(actor, org, branch_id, day, space_id \\ nil, request \\ :all) do
    if branch_id in 1..9_223_372_036_854_775_807 and
         (is_nil(space_id) or space_id in 1..9_223_372_036_854_775_807) and match?(%Date{}, day) and
         (request == :all or
            match?({:page, _, sort} when sort in [nil, "", "name", "date"], request)) do
      read_week(actor, org, branch_id, day, space_id, request)
    else
      {:error, :invalid_filters}
    end
  end

  defp read_week(actor, org, branch_id, day, space_id, request) do
    Access.run_in_block(actor, org, :groups, :group_classes, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- Access.branch(member, branch_id) do
        {left, _} = Calendar.bounds(day, branch)
        {right, _} = Calendar.bounds(Date.add(day, 7), branch)

        now = DateTime.utc_now()
        # One representative per series: first open future date, otherwise the earliest.
        week =
          from(s in Session,
            where: s.branch_id == ^branch.id and s.starts_at >= ^left and s.starts_at < ^right,
            distinct: s.series_id,
            order_by: [
              desc: is_nil(s.cancelled_at) and s.starts_at >= ^now,
              asc: s.starts_at,
              asc: s.id
            ],
            select: %{id: s.id}
          )
          |> filter_week_space(space_id)

        query =
          from(s in Session,
            join: chosen in subquery(week),
            on: chosen.id == s.id,
            join: series in Series,
            on: series.id == s.series_id and series.kind == :group,
            join: p in Performer,
            on: p.id == s.performer_id,
            select: %{series: series, session: s, trainer: p.name}
          )

        query =
          if match?({:page, _, "name"}, request),
            do: order_by(query, [_, _, series], fragment("lower(?)", series.name)),
            else: query

        query = order_by(query, [s], [s.starts_at, s.id])

        page =
          case request do
            :all -> %{rows: Repo.all(query)}
            {:page, n, _} -> Ritmica.ListPage.read(query, n)
          end

        counts =
          Repo.all(
            from(s in Session,
              where: s.series_id in ^Enum.map(page.rows, & &1.series.id),
              group_by: s.series_id,
              select: {s.series_id, count(s.id)}
            )
          )
          |> Map.new()

        rows =
          decorate_dates(page.rows)
          |> Enum.map(&Map.put(&1, :count, Map.fetch!(counts, &1.series.id)))

        {:ok, if(request == :all, do: rows, else: %{page | rows: rows})}
      end
    end)
  end

  defp filter_week_space(query, space_id) when is_integer(space_id),
    do: where(query, [session], session.space_id == ^space_id)

  defp filter_week_space(query, _), do: query

  def schedule_trainers(actor, org, branch_id, kind) do
    series_access(actor, org, kind, :read, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- series_branch(member, org, branch_id, kind) do
        ids =
          from(s in Session,
            join: series in Series,
            on: series.id == s.series_id,
            where:
              series.organization_id == ^org and series.branch_id == ^branch.id and
                series.kind == ^kind,
            select: s.performer_id
          )

        {:ok,
         Repo.all(
           from(p in Performer,
             where: p.organization_id == ^org and p.id in subquery(ids),
             order_by: [p.name, p.id],
             select: %{id: p.id, name: p.name, thumbnail_data: p.thumbnail_data}
           )
         )}
      end
    end)
  end

  def schedules(actor, org, branch_id, filters \\ %{}, kind \\ :group, request \\ :all) do
    if branch_id in 1..9_223_372_036_854_775_807 and valid_filters?(filters) and
         (request == :all or match?({:page, _}, request)) do
      read_schedules(actor, org, branch_id, filters, kind, request)
    else
      {:error, :invalid_filters}
    end
  end

  defp valid_filters?(filters) when is_map(filters) and not is_struct(filters) do
    Enum.all?(filters, fn
      {key, value} when key in [:trainer, :search, :customer] ->
        Ritmica.TextValidation.optional_text?(value, 100)

      {key, value} when key in [:trainer_id, :space_id] ->
        is_nil(value) or value in 1..9_223_372_036_854_775_807

      {:day, day} ->
        is_nil(day) or match?(%Date{}, day)

      _ ->
        false
    end)
  end

  defp valid_filters?(_), do: false

  defp read_schedules(actor, org, branch_id, filters, kind, request) do
    series_access(actor, org, kind, :read, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- series_branch(member, org, branch_id, kind) do
        query =
          from(series in Series,
            as: :series,
            join: service in Service,
            as: :schedule_service,
            on: service.id == series.service_id,
            left_join: category in Category,
            on:
              category.id == service.category_id and
                category.organization_id == service.organization_id,
            join: s in Session,
            on: s.series_id == series.id,
            join: trainer in Performer,
            on: trainer.id == s.performer_id,
            left_join: space in Space,
            on: space.id == s.space_id and space.branch_id == s.branch_id,
            where:
              series.organization_id == ^org and series.branch_id == ^branch.id and
                series.kind == ^kind,
            group_by: [series.id, service.id, category.id],
            order_by: [desc: max(s.starts_at), desc: series.id],
            select: %{
              series: series,
              service: service.name,
              category: category.name,
              first: min(s.starts_at),
              last: max(s.starts_at),
              count: count(s.id),
              trainers: fragment("array_agg(DISTINCT ?)", trainer.name),
              trainer_ids: fragment("array_agg(DISTINCT ?)", trainer.id),
              rooms: fragment("array_agg(DISTINCT coalesce(?, ?))", space.name, "Не указано"),
              weekdays:
                fragment(
                  "array_agg(DISTINCT extract(isodow FROM timezone(?, ? AT TIME ZONE 'UTC'))::int)",
                  ^branch.time_zone,
                  s.starts_at
                ),
              times:
                fragment(
                  "array_agg(DISTINCT concat(to_char(timezone(?, ? AT TIME ZONE 'UTC'), 'HH24:MI'), '–', to_char(timezone(?, ? AT TIME ZONE 'UTC'), 'HH24:MI')))",
                  ^branch.time_zone,
                  s.starts_at,
                  ^branch.time_zone,
                  s.ends_at
                )
            }
          )
          |> filter_schedules(filters || %{}, member, branch)

        decorate = fn rows ->
          if kind == :personal, do: personal_summary(rows, member, branch), else: rows
        end

        case request do
          :all ->
            {:ok, decorate.(Repo.all(query))}

          {:page, n} ->
            result = Ritmica.ListPage.read(query, n)
            {:ok, Map.update!(result, :rows, decorate)}
        end
      end
    end)
  end

  # Match all criteria on one occurrence, keeping the complete series for the summary.
  defp filter_schedules(query, filters, member, branch) do
    if map_size(filters) == 0 do
      query
    else
      matches =
        from(s in Session, where: s.series_id == parent_as(:series).id)
        |> filter_day(filters[:day], branch)
        |> filter_trainer(filters[:trainer_id], filter_term(filters, :trainer))
        |> filter_space(filters[:space_id])
        |> filter_schedule_search(filter_term(filters, :search), member, true)
        |> filter_schedule_search(filter_term(filters, :customer), member, false)

      where(query, [], exists(subquery(matches)))
    end
  end

  defp filter_day(query, %Date{} = day, branch) do
    {left, right} = Calendar.bounds(day, branch)
    where(query, [s], s.starts_at >= ^left and s.starts_at < ^right and is_nil(s.cancelled_at))
  end

  defp filter_day(query, _, _), do: query

  defp filter_term(filters, field), do: String.trim(Map.get(filters, field) || "")

  defp filter_trainer(query, id, _) when is_integer(id),
    do: where(query, [s], s.performer_id == ^id)

  defp filter_trainer(query, _, ""), do: query

  defp filter_trainer(query, _, search) do
    from(s in query,
      join: trainer in Performer,
      on: trainer.id == s.performer_id,
      where: Ritmica.Search.contains_ci(trainer.name, ^search)
    )
  end

  defp filter_space(query, space_id) when is_integer(space_id),
    do: where(query, [s], s.space_id == ^space_id)

  defp filter_space(query, _), do: query

  defp decorate_dates(rows) do
    sessions = Spaces.decorate(Enum.map(rows, & &1.session))
    Enum.zip_with(rows, sessions, &Map.put(&1, :session, &2))
  end

  defp filter_schedule_search(query, "", _, _), do: query

  defp filter_schedule_search(query, search, member, include_service?) do
    service_match =
      if include_service?,
        do:
          dynamic(
            [s],
            Ritmica.Search.contains_ci(parent_as(:schedule_service).name, ^search)
          ),
        else: dynamic(false)

    if Ritmica.Permissions.available?(member, :customers) do
      patterns = if Access.contacts?(member), do: Ritmica.Phone.search_patterns(search), else: []

      guest_match =
        dynamic(
          [s, ..., b, c],
          Ritmica.Search.contains_ci(c.name, ^search) or
            Ritmica.Search.phone_matches(c.phone, ^patterns)
        )

      from(s in query,
        left_join: b in Booking,
        on: b.session_id == s.id,
        left_join: c in Customer,
        on: c.id == b.customer_id and c.branch_id == s.branch_id,
        where: ^dynamic(^service_match or ^guest_match)
      )
    else
      where(query, ^service_match)
    end
  end

  def series(actor, org, branch_id, id, kind \\ :group) do
    series_access(actor, org, kind, :read, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- series_branch(member, org, branch_id, kind),
           {:ok, series} <-
             Access.found(
               Repo.get_by(Series, organization_id: org, branch_id: branch_id, id: id, kind: kind)
             ),
           {:ok, service} <- Access.found(Repo.get(Service, series.service_id)) do
        dates =
          Repo.all(
            from(s in Session,
              join: p in Performer,
              on: p.id == s.performer_id,
              where: s.series_id == ^series.id,
              order_by: [s.starts_at, s.id],
              select: %{session: s, trainer: p.name}
            )
          )

        Ritmica.Visits.Relations.rows(
          dates,
          :series_sessions,
          {:series, series.id},
          :session,
          & &1.session.id
        )

        ids = Enum.map(dates, & &1.session.id)

        participants =
          Repo.all(
            from(b in Ritmica.Scheduling.Booking,
              where: b.session_id in ^ids and b.status in [:confirmed, :completed],
              group_by: b.session_id,
              select: {b.session_id, type(sum(b.seats), :integer)}
            )
          )
          |> Map.new()

        dates =
          Enum.map(
            decorate_dates(dates),
            &Map.put(&1, :seats, Map.get(participants, &1.session.id, 0))
          )

        dates = if kind == :personal, do: personal_dates(dates, member), else: dates
        sessions = Enum.map(dates, & &1.session)
        breaks = Ritmica.Scheduling.SeriesCommands.group_series_breaks(series.id)

        protection = SeriesCommands.group_series_protection(series, sessions, breaks)
        regular = SeriesCommands.regular_ids(sessions, branch)

        editable =
          cond do
            protection -> SeriesCommands.editable_session_ids(series, sessions, branch)
            breaks != [] or length(regular) != length(sessions) -> regular
            true -> nil
          end

        {:ok,
         %{
           series: series,
           service: service.name,
           dates: dates,
           breaks: breaks,
           revision:
             Ritmica.Scheduling.SeriesCommands.group_series_revision(series, sessions, breaks),
           editable_ids: editable,
           regular_ids: regular,
           protection: protection,
           protected?: protection != nil
         }}
      end
    end)
  end

  def preview_spaces(actor, org, branch_id, kind, service, specs, excluded)
      when is_list(excluded) do
    preview_spaces(actor, org, branch_id, kind, service, specs, %{
      exclude_sessions: excluded,
      customers: []
    })
  end

  def preview_spaces(actor, org, branch_id, kind, service, specs, %{
        exclude_sessions: excluded,
        customers: customers
      }) do
    series_access(actor, org, kind, :read, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- series_branch(member, org, branch_id, kind) do
        offers =
          Ritmica.Scheduling.Offers.for_service(branch, service, :any, member)
          |> Map.new(&{&1.performer_id, &1})

        rows =
          for %{performer_id: performer, starts_at: start} = spec <- specs,
              offer = offers[performer],
              offer do
            spec
            |> Map.put_new(:ends_at, DateTime.add(start, offer.duration_minutes * 60, :second))
            |> Map.merge(%{
              branch_id: branch.id,
              service_id: service,
              buffer_before_minutes: offer.buffer_before_minutes,
              buffer_after_minutes: offer.buffer_after_minutes
            })
          end

        if length(rows) == length(specs) do
          preview = Spaces.report(org, rows, exclude_sessions: excluded)
          {:ok, report_conflicts(branch, preview, excluded, member, customers)}
        else
          {:error, :unavailable}
        end
      end
    end)
  end

  defp report_conflicts(_, [], _, _, _), do: []

  defp report_conflicts(branch, rows, excluded, member, customers) do
    org = branch.organization_id

    spans =
      Enum.map(rows, fn row ->
        {left, right} = Calendar.occupied_span(row.starts_at, row.ends_at, row)
        {row, left, right}
      end)

    left = spans |> Enum.map(&elem(&1, 1)) |> Enum.min(DateTime)
    right = spans |> Enum.map(&elem(&1, 2)) |> Enum.max(DateTime)
    performers = Enum.map(rows, & &1.performer_id) |> Enum.uniq()

    ignored =
      Repo.all(
        from(s in Session,
          where: s.organization_id == ^org and s.id in ^excluded,
          select: s.occupancy_id
        )
      )

    booked =
      Repo.all(
        from(o in Ritmica.Scheduling.Occupancy,
          where:
            o.organization_id == ^org and o.performer_id in ^performers and o.active and
              o.id not in ^ignored and o.starts_at < ^right and o.ends_at > ^left,
          select: {o.performer_id, o.starts_at, o.ends_at}
        )
      )

    visits = customer_visits(member, customers, left, right)
    rules = Ritmica.Scheduling.Workdays.rules_by_performer(branch, performers)

    windows =
      Ritmica.Scheduling.Window.overlapping(branch, performers, {left, right})
      |> Enum.group_by(& &1.performer_id)

    {reviewed, _} =
      Enum.map_reduce(spans, booked, fn {row, left, right}, busy ->
        conflict? =
          Enum.any?(busy, fn {performer, start, finish} ->
            row.performer_id == performer and DateTime.before?(left, finish) and
              DateTime.before?(start, right)
          end)

        customer_busy? =
          Enum.any?(visits, fn {start, finish} ->
            DateTime.before?(row.starts_at, finish) and DateTime.before?(start, row.ends_at)
          end)

        shifts = Map.get(rules, row.performer_id, [])
        slots = Map.get(windows, row.performer_id, [])

        fits? =
          SeriesCommands.group_fits?(
            branch,
            row.service_id,
            row,
            {left, right},
            slots,
            &Calendar.working(branch, &1, shifts, slots),
            shifts
          )

        errors =
          [
            row.error,
            if(conflict?, do: "Исполнитель занят"),
            if(customer_busy?, do: "У клиента уже есть запись"),
            if(!fits?, do: "Вне смены, перерыв или закрытое время")
          ]
          |> Enum.reject(&is_nil/1)

        error = if errors != [], do: Enum.join(errors, " · ")
        {Map.put(row, :error, error), [{row.performer_id, left, right} | busy]}
      end)

    reviewed
  end

  defp customer_visits(_, [], _, _), do: []

  defp customer_visits(member, customers, left, right) do
    if Permissions.available?(member, :customers) and Permissions.available?(member, :book) do
      Repo.all(
        from([b, _] in Journal.scoped_bookings(member),
          where:
            b.customer_id in ^customers and b.status == :confirmed and
              b.starts_at < ^right and b.ends_at > ^left,
          select: {b.starts_at, b.ends_at}
        )
      )
    else
      []
    end
  end

  def change_session(
        actor,
        org,
        branch_id,
        id,
        start,
        capacity,
        expected,
        kind \\ :group,
        edits \\ %{}
      )

  def change_session(actor, org, branch_id, id, start, capacity, expected, kind, edits)
      when is_struct(start, DateTime) and capacity in 1..2_147_483_647 and
             (kind == :group or (kind == :personal and capacity == 1)) and is_map(edits) do
    change_session_access(actor, org, kind, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- change_session_branch(member, org, branch_id, kind),
           [session] <- Session.lock_many(org, [id]),
           %Series{kind: ^kind} <- Repo.get(Series, session.series_id),
           true <-
             session.branch_id == branch.id and
               Scope.performer_allowed?(member, session.performer_id) and
               is_nil(session.cancelled_at) and
               is_nil(session.attendance_closed_at),
           true <-
             DateTime.after?(session.starts_at, DateTime.utc_now()) and
               DateTime.after?(start, DateTime.utc_now()) and
               not Ritmica.ShiftCancellations.Closing.session_closing?(id),
           rows =
             Repo.all(
               from(b in Ritmica.Scheduling.Booking,
                 where: b.session_id == ^id and b.status in [:confirmed, :completed],
                 order_by: b.id,
                 lock: "FOR NO KEY UPDATE"
               )
             ),
           true <-
             session_revision(session, rows) == expected and
               Enum.sum_by(rows, & &1.seats) <= capacity,
           {:ok, changes} <- session_changes(session, start, capacity, edits),
           :ok <- move_session_time(actor, branch, member, session, rows, changes),
           {:ok, [%{space_id: space_id}]} <-
             Spaces.check(org, [Map.merge(Map.from_struct(session), changes)],
               lock: true,
               exclude_sessions: [session.id]
             ),
           changes = Map.put(changes, :space_id, space_id),
           {:ok, updated} <- Repo.update(Ecto.Changeset.change(session, changes)),
           :ok <- Ritmica.Scheduling.JournalChanges.notify([updated], :status),
           {:ok, _} <-
             Ritmica.Audit.record(
               actor,
               org,
               "class_session.changed",
               id,
               branch_id,
               "class_session"
             ) do
        {:ok, updated}
      else
        {:error, _} = error -> error
        _ -> {:error, :stale_selection}
      end
    end)
  end

  def change_session(_, _, _, _, _, _, _, _, _), do: {:error, :invalid_sessions}

  defp change_session_branch(member, org, branch, :group), do: Scope.branch(member, org, branch)

  defp change_session_branch(member, org, branch, :personal),
    do: series_branch(member, org, branch, :personal)

  defp change_session_access(actor, org, :group, action),
    do: Access.run_in_block(actor, org, :edit_groups, :group_classes, action, "FOR NO KEY UPDATE")

  defp change_session_access(actor, org, :personal, action),
    do: series_access(actor, org, :personal, :write, action)

  defdelegate session_revision(session, rows), to: Ritmica.Scheduling.JournalSync

  defp session_changes(session, start, capacity, edits) do
    finish =
      Map.get_lazy(edits, :ends_at, fn ->
        DateTime.add(
          start,
          DateTime.diff(session.ends_at, session.starts_at, :microsecond),
          :microsecond
        )
      end)

    changes = %{
      capacity: capacity,
      starts_at: start,
      ends_at: finish,
      space_id: Map.get(edits, :space_id, session.space_id)
    }

    if is_struct(finish, DateTime) and
         Ritmica.Scheduling.SeriesCommands.valid_session_spec?(
           Map.put(changes, :performer_id, session.performer_id)
         ) do
      {:ok, %{changes | starts_at: Calendar.utc(start), ends_at: Calendar.utc(finish)}}
    else
      {:error, :invalid_sessions}
    end
  end

  def preview_existing_spaces(actor, org, branch_id, kind, sessions) do
    change_session_access(actor, org, kind, fn member ->
      with :ok <- manager(member),
           {:ok, _} <- change_session_branch(member, org, branch_id, kind),
           true <-
             Enum.all?(
               sessions,
               &(&1.branch_id == branch_id and Scope.performer_allowed?(member, &1.performer_id))
             ) do
        {:ok, Spaces.report(org, sessions, exclude_sessions: Enum.map(sessions, & &1.id))}
      else
        {:error, _} = error -> error
        _ -> {:error, :forbidden}
      end
    end)
  end

  def change_spaces(actor, org, branch_id, series_id, kind, selections, key)
      when is_map(selections) and map_size(selections) in 1..104 do
    change_session_access(actor, org, kind, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- change_session_branch(member, org, branch_id, kind),
           %Series{kind: ^kind, branch_id: ^branch_id} <- Repo.get(Series, series_id) do
        Command.run(
          org,
          "class_session_spaces",
          key,
          {actor, series_id, selections},
          fn ->
            sessions = Session.lock_many(org, Map.keys(selections))
            now = DateTime.utc_now()

            with true <-
                   length(sessions) == map_size(selections) and
                     Enum.all?(sessions, fn session ->
                       session.series_id == series_id and
                         Scope.performer_allowed?(member, session.performer_id) and
                         is_nil(session.cancelled_at) and is_nil(session.attendance_closed_at) and
                         DateTime.after?(session.starts_at, now) and
                         not Ritmica.ShiftCancellations.Closing.session_closing?(session.id) and
                         selections[session.id].updated_at == session.updated_at
                     end),
                 rows = Enum.map(sessions, &Map.put(&1, :space_id, selections[&1.id].space_id)),
                 {:ok, checked} <-
                   Spaces.check(org, rows,
                     lock: true,
                     exclude_sessions: Map.keys(selections)
                   ) do
              :ok = Ritmica.Scheduling.JournalChanges.notify(checked, :status)

              Enum.reduce_while(checked, {:ok, []}, fn row, {:ok, ids} ->
                original = Enum.find(sessions, &(&1.id == row.id))

                with {:ok, _} <-
                       Repo.update(Ecto.Changeset.change(original, space_id: row.space_id)),
                     {:ok, _} <-
                       Ritmica.Audit.record(
                         actor,
                         org,
                         "class_session.changed",
                         row.id,
                         branch.id,
                         "class_session"
                       ) do
                  {:cont, {:ok, [row.id | ids]}}
                else
                  error -> {:halt, error}
                end
              end)
            else
              false -> {:error, :stale_selection}
              error -> error
            end
          end,
          &{:ok, &1}
        )
      else
        {:error, _} = error -> error
        _ -> {:error, :not_found}
      end
    end)
  end

  def preview_session(actor, org, branch_id, id, capacity, start, finish, space_id, kind) do
    change_session_access(actor, org, kind, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- change_session_branch(member, org, branch_id, kind),
           %Session{branch_id: ^branch_id} = session <- Repo.get(Session, id),
           %Series{kind: ^kind} <- Repo.get(Series, session.series_id),
           true <- Scope.performer_allowed?(member, session.performer_id),
           {:ok, changes} <-
             session_changes(session, start, capacity, %{ends_at: finish, space_id: space_id}),
           true <- preview_trainer?(branch, member, session, changes),
           {:ok, [resolved]} <-
             Spaces.check(org, [Map.merge(Map.from_struct(session), changes)],
               exclude_sessions: [id]
             ) do
        {:ok, resolved.space_id}
      else
        {:error, _} = error -> error
        _ -> {:error, :unavailable}
      end
    end)
  end

  defp preview_trainer?(_branch, _member, %{starts_at: start, ends_at: finish}, %{
         starts_at: start,
         ends_at: finish
       }),
       do: true

  defp preview_trainer?(branch, member, session, changes) do
    {left, right} = span = Calendar.occupied_span(changes.starts_at, changes.ends_at, session)

    occupied =
      Repo.exists?(
        from(o in Ritmica.Scheduling.Occupancy,
          where:
            o.organization_id == ^session.organization_id and
              o.performer_id == ^session.performer_id and o.active and
              o.id != ^session.occupancy_id and o.starts_at < ^right and o.ends_at > ^left
        )
      )

    not occupied and
      Ritmica.Scheduling.SeriesCommands.session_time_available?(
        branch,
        session,
        changes.starts_at,
        span,
        Ritmica.Permissions.available?(member, :edit_schedule)
      )
  end

  defp move_session_time(
         _actor,
         _branch,
         _member,
         %{starts_at: start, ends_at: finish},
         _rows,
         %{starts_at: start, ends_at: finish}
       ),
       do: :ok

  defp move_session_time(actor, branch, member, session, rows, %{
         starts_at: start,
         ends_at: finish
       }) do
    alias Ritmica.Scheduling.{Event, Occupancy, Projection}

    {left, right} = span = Calendar.occupied_span(start, finish, session)
    old = Repo.get!(Occupancy, session.occupancy_id)

    with true <- Enum.all?(rows, &(&1.status == :confirmed and not &1.payment_hold)),
         true <- Scope.assigned?(branch, session.performer_id),
         [_] <- Scope.lock_performers(branch.organization_id, [session.performer_id], :write),
         false <-
           Repo.exists?(
             from(s in Session,
               where:
                 s.series_id == ^session.series_id and s.starts_at == ^start and
                   s.id != ^session.id
             )
           ),
         true <-
           Ritmica.Scheduling.SeriesCommands.session_time_available?(
             branch,
             session,
             start,
             span,
             Ritmica.Permissions.available?(member, :edit_schedule)
           ),
         {:ok, moved} <-
           old
           |> Ecto.Changeset.change(starts_at: left, ends_at: right)
           |> Ecto.Changeset.exclusion_constraint(:performer_id,
             name: :performer_occupancies_no_overlap
           )
           |> Repo.update(mode: :savepoint),
         :ok <- Projection.invalidate_spans([old, moved]) do
      Enum.reduce_while(rows, :ok, fn previous, :ok ->
        with {:ok, booking} <-
               Repo.update(Ecto.Changeset.change(previous, starts_at: start, ends_at: finish)),
             :ok <- Ritmica.Passes.retime_group_visit(booking),
             {:ok, _} <- Event.group_moved(previous, booking, actor) do
          {:cont, :ok}
        else
          error -> {:halt, error}
        end
      end)
    else
      _ -> {:error, :unavailable}
    end
  end

  def set_public_booking_mode(actor, org, branch, session_id, mode, kind \\ :group)
      when mode in [:online, :phone, :hidden] do
    series_access(actor, org, kind, :write, fn member ->
      with :ok <- manager(member),
           {:ok, %Session{branch_id: ^branch}} <-
             Ritmica.Scheduling.SeriesCommands.note_target(member, :session, session_id),
           [session] <- Session.lock_many(org, [session_id]),
           %Series{kind: ^kind} <- Repo.get(Series, session.series_id),
           true <- is_nil(session.cancelled_at),
           {:ok, session} <-
             Repo.update(Ecto.Changeset.change(session, public_booking_mode: mode)),
           {:ok, _} <- Ritmica.Audit.record(actor, org, "class_session.booking_mode", session.id) do
        {:ok, session}
      else
        %Series{} -> {:error, :not_found}
        nil -> {:error, :not_found}
        false -> {:error, :invalid_transition}
        [] -> {:error, :not_found}
        {:ok, %Session{}} -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def session(actor, org, branch_id, id, kind \\ :group) do
    series_access(actor, org, kind, :read, fn member ->
      with {:ok, branch} <- series_branch(member, org, branch_id, kind),
           {:ok, %Session{branch_id: ^branch_id}} <-
             Ritmica.Scheduling.SeriesCommands.note_target(member, :session, id),
           {session, seats} <-
             Repo.one(Session.with_seat_count(from(s in Session, where: s.id == ^id))),
           true <- Scope.performer_allowed?(member, session.performer_id),
           {:ok, %{kind: ^kind} = series} <- Access.found(Repo.get(Series, session.series_id)),
           {:ok, service} <- Access.found(Repo.get(Service, session.service_id)),
           {:ok, trainer} <- Access.found(Repo.get(Performer, session.performer_id)) do
        {:ok,
         %{
           session: hd(Spaces.decorate([session])),
           series: series,
           service: service.name,
           trainer: trainer.name,
           remaining: session.capacity - seats,
           participants: Journal.session_participants(member, session.id),
           closing?:
             is_nil(session.cancelled_at) and
               Ritmica.ShiftCancellations.Closing.session_closing?(id),
           can_book?: Calendar.in_booking_window?(session.starts_at, branch, DateTime.utc_now()),
           can_cancel?: Access.bulk_cancellation?(member)
         }}
      else
        {:ok, %Session{}} -> {:error, :not_found}
        {:ok, %Series{}} -> {:error, :not_found}
        false -> {:error, :not_found}
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  @doc "Create all new customers and their series as one command, rolling back on any conflict."
  def with_new_customers(attrs, create_customers, save_series) do
    Repo.transaction(fn ->
      with {:ok, customers} <- create_customers.(),
           complete = Map.update!(attrs, :customers, &(&1 ++ customers)),
           {:ok, result} <- save_series.(complete) do
        result
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def create(actor, org, branch, service, attrs, key) do
    kind = Map.get(attrs, :kind, :group)

    series_access(actor, org, kind, :write, fn member ->
      with :ok <- manager(member),
           {:ok, scope} <- series_branch(member, org, branch, kind),
           :ok <- authorize_new_customer(member, kind, attrs) do
        Command.run(
          org,
          "create_class_series",
          key,
          {actor, branch, service, attrs},
          fn ->
            lock_break_performers(org, attrs)

            with {:ok, %{series: series, sessions: sessions}} <-
                   Ritmica.Scheduling.SeriesCommands.create_series(
                     actor,
                     org,
                     branch,
                     service,
                     attrs
                   ),
                 :ok <-
                   Ritmica.Scheduling.SeriesCommands.link_group_breaks(
                     actor,
                     scope,
                     series,
                     attrs,
                     key
                   ),
                 :ok <-
                   book_series(actor, org, branch, sessions, Map.get(attrs, :customers, []), key),
                 do: {:ok, [series.id]}
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  def create_work_schedule_entry(actor, org, branch, service, spec, customer, payment, key) do
    lock = if is_tuple(payment), do: "FOR NO KEY UPDATE", else: "FOR SHARE"

    Access.run_locked(actor, org, :edit_schedule, lock, fn member ->
      with :ok <- manager(member),
           {:ok, _} <- series_branch(member, org, branch, :personal),
           true <- Permissions.available?(member, :journal) || {:error, :forbidden},
           :ok <- authorize_work_schedule_payment(member, org, customer, payment) do
        Command.run(
          org,
          "create_work_schedule_entry",
          key,
          {actor, branch, service, spec, customer, payment},
          fn ->
            spec = if customer, do: Map.put(spec, :public_booking_mode, :hidden), else: spec

            with %Service{name: name} <- Repo.get_by(Service, organization_id: org, id: service),
                 {:ok, session} <-
                   Ritmica.Scheduling.SeriesCommands.create_work_schedule_session(
                     actor,
                     org,
                     branch,
                     service,
                     name,
                     spec
                   ),
                 :ok <-
                   book_work_schedule_entry(actor, org, branch, session, customer, payment, key),
                 do: {:ok, [session.id]},
                 else: (
                   nil -> {:error, :unavailable}
                   error -> error
                 )
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  defp authorize_work_schedule_payment(_, _, nil, :later), do: :ok

  defp authorize_work_schedule_payment(member, org, customer, payment)
       when is_integer(customer) and customer > 0 do
    case payment do
      :later ->
        authorize_new_customer(member, :personal, %{customers: [customer]})

      {:cash, amount, currency} when is_integer(amount) and amount > 0 and is_binary(currency) ->
        with :ok <- authorize_new_customer(member, :personal, %{customers: [customer]}),
             true <- Permissions.available?(member, :finance) and Blocks.enabled?(org, :payments) do
          :ok
        else
          false -> {:error, :forbidden}
          error -> error
        end

      _ ->
        {:error, :invalid_payment}
    end
  end

  defp authorize_work_schedule_payment(_, _, _, _), do: {:error, :invalid_payment}

  defp book_work_schedule_entry(_, _, _, _, nil, :later, _), do: :ok

  defp book_work_schedule_entry(actor, org, branch, session, customer, payment, key) do
    request = %{branch_id: branch, session_id: session.id}

    with {:ok, [booking]} <- Bookings.book(actor, org, key <> ":booking", customer, [request]) do
      charge_work_schedule_entry(actor, org, booking, payment, key)
    end
  end

  defp charge_work_schedule_entry(_, _, _, :later, _), do: :ok

  defp charge_work_schedule_entry(actor, org, id, {:cash, amount, currency}, key) do
    with %Booking{price_minor: ^amount, currency: ^currency} <- Repo.get(Booking, id),
         {:ok, _} <- Payments.charge(actor, org, key <> ":cash", [id], :cash) do
      :ok
    else
      {:error, reason} -> {:error, {:payment, reason}}
      _ -> {:error, :price_changed}
    end
  end

  def edit(actor, org, branch, series, service, attrs, revision, key) do
    kind = Map.get(attrs, :kind, :group)

    series_access(actor, org, kind, :write, fn member ->
      with :ok <- manager(member),
           {:ok, _} <- series_branch(member, org, branch, kind),
           :ok <- authorize_customers(kind, attrs) do
        Command.run(
          org,
          "edit_class_series",
          key,
          {actor, branch, series, service, attrs, revision},
          fn ->
            with {:ok, %{sessions: sessions}} <-
                   Ritmica.Scheduling.SeriesCommands.change_group_series(
                     actor,
                     org,
                     branch,
                     series,
                     revision,
                     {:edit, service, attrs, key},
                     kind
                   ),
                 :ok <-
                   book_series(actor, org, branch, sessions, Map.get(attrs, :customers, []), key),
                 do: {:ok, [series]}
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  def delete(actor, org, branch, series, revision, key, kind \\ :group) do
    series_access(actor, org, kind, :write, fn member ->
      with :ok <- manager(member), {:ok, _} <- series_branch(member, org, branch, kind) do
        Command.run(
          org,
          "delete_class_series",
          key,
          {actor, branch, series, revision, kind},
          fn ->
            with {:ok, _} <-
                   Ritmica.Scheduling.SeriesCommands.change_group_series(
                     actor,
                     org,
                     branch,
                     series,
                     revision,
                     :delete,
                     kind
                   ),
                 do: {:ok, [series]}
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  defp series_access(actor, org, :personal, mode, callback),
    do:
      Access.run_locked(
        actor,
        org,
        if(mode == :read, do: :journal, else: :edit_schedule),
        "FOR SHARE",
        callback
      )

  defp series_access(actor, org, :group, mode, callback),
    do:
      Access.run_in_block(
        actor,
        org,
        if(mode == :read, do: :groups, else: :edit_groups),
        :group_classes,
        callback
      )

  defp series_access(_, _, _, _, _), do: {:error, :forbidden}

  defp series_branch(member, org, id, :personal) do
    case Scope.branch(member, org, id) do
      {:ok, %{schedule_mode: :pro}} = branch -> branch
      {:ok, _} -> {:error, :forbidden}
      error -> error
    end
  end

  defp series_branch(member, _, id, :group), do: Access.branch(member, id)

  defp authorize_customers(:personal, attrs) do
    customers = Map.get(attrs, :customers, [])
    if is_list(customers) && length(customers) <= 1, do: :ok, else: {:error, :invalid_requests}
  end

  defp authorize_customers(_, _), do: :ok

  defp authorize_new_customer(member, :personal, attrs) do
    case Map.get(attrs, :customers, []) do
      [] ->
        :ok

      [id] when is_integer(id) and id > 0 ->
        if Permissions.available?(member, :customers) and Permissions.available?(member, :book),
          do: :ok,
          else: {:error, :forbidden}

      _ ->
        {:error, :invalid_requests}
    end
  end

  defp authorize_new_customer(_, _, _), do: :ok

  defp personal_summary(rows, member, branch) do
    ids = Enum.map(rows, & &1.series.id)
    data = Repo.all(from(s in Session, where: s.series_id in ^ids, order_by: [s.starts_at, s.id]))

    payments? =
      data != [] && (member.role == :owner || (member.role == :admin && member.refund_payments)) &&
        Ritmica.Blocks.enabled?(member.organization_id, :payments)

    bookings = personal_bookings(data, member, payments?)
    grouped = Enum.group_by(data, & &1.series_id)
    now = DateTime.utc_now()

    Enum.map(rows, fn row ->
      dates = grouped[row.series.id] || []
      guests = dates |> Enum.map(&bookings[&1.id]) |> Enum.reject(&is_nil/1)

      upcoming =
        Enum.count(dates, &(is_nil(&1.cancelled_at) && DateTime.after?(&1.starts_at, now)))

      Map.merge(row, %{
        guests: guests,
        upcoming: upcoming,
        payment_status: series_payment_status(guests, payments?),
        branch: branch.id
      })
    end)
  end

  defp personal_dates(dates, member) do
    bookings = dates |> Enum.map(& &1.session) |> personal_bookings(member)
    Enum.map(dates, &Map.put(&1, :guest, bookings[&1.session.id]))
  end

  defp personal_bookings(sessions, member, payments? \\ false) do
    ids = Enum.map(sessions, & &1.id)
    contacts? = Access.contacts?(member)

    Repo.all(
      from(b in Booking,
        join: c in Customer,
        on: c.id == b.customer_id,
        where: b.session_id in ^ids and b.status in [:confirmed, :completed],
        select:
          {b.session_id,
           %{
             id: b.id,
             name: c.name,
             customer_id: c.id,
             branch_id: c.branch_id,
             phone: fragment("CASE WHEN ? THEN ? ELSE NULL END", ^contacts?, c.phone),
             confirmed?: b.status == :confirmed and not b.payment_hold,
             booking: b
           }}
      )
    )
    |> Map.new(fn {id, entry} ->
      {booking, person} = Map.pop(entry, :booking)
      status = if payments?, do: booking_payment_status(booking)
      {id, Map.put(person, :payment_status, status)}
    end)
  end

  defp booking_payment_status(booking) do
    due = Ritmica.Payments.current_balance(booking, [])

    cond do
      booking.price_minor == 0 -> :free
      due == 0 -> :paid
      due < booking.price_minor -> :partial
      booking.payment_hold -> :pending
      true -> :unpaid
    end
  end

  defp series_payment_status([], _), do: nil
  defp series_payment_status(_, false), do: nil

  defp series_payment_status(guests, true) do
    states = Enum.map(guests, & &1.payment_status)

    cond do
      Enum.all?(states, &(&1 == :free)) -> :free
      Enum.all?(states, &(&1 in [:paid, :free])) -> :paid
      Enum.any?(states, &(&1 in [:paid, :partial])) -> :partial
      Enum.any?(states, &(&1 == :pending)) -> :pending
      true -> :unpaid
    end
  end

  defp lock_break_performers(org, %{breaks: [_ | _] = breaks, sessions: sessions}),
    do: Scope.lock_performers(org, Enum.map(breaks ++ sessions, & &1.performer_id), :write)

  defp lock_break_performers(_, _), do: :ok

  defp book_series(actor, org, branch, sessions, customers, key)
       when is_list(customers) and length(customers) <= 30 do
    requests = Enum.map(sessions, &%{branch_id: branch, session_id: &1.id})

    customers
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce_while(:ok, fn customer, :ok ->
      case Bookings.book(actor, org, "#{key}:#{customer}", customer, requests) do
        {:ok, _} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, {:participants, reason}}}
      end
    end)
  end

  defp book_series(_, _, _, _, _, _), do: {:error, :invalid_requests}

  def add(actor, org, series, specs, key) do
    Access.run_in_block(actor, org, :edit_groups, :group_classes, fn member ->
      with :ok <- manager(member),
           {:ok, _} <- Ritmica.Scheduling.SeriesCommands.note_target(member, :series, series) do
        Command.run(
          org,
          "add_class_dates",
          key,
          {actor, series, specs},
          fn ->
            with {:ok, sessions} <-
                   Ritmica.Scheduling.SeriesCommands.add_sessions(actor, org, series, specs),
                 do: {:ok, Enum.map(sessions, & &1.id)}
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  def replace(actor, org, series, selection, trainer) do
    Access.run_in_block(actor, org, :edit_groups, :group_classes, fn _ ->
      Ritmica.Scheduling.SeriesCommands.replace_trainer(actor, org, series, selection, trainer)
    end)
  end

  defp manager(%{role: role}) when role in [:admin, :owner], do: :ok
  defp manager(_), do: {:error, :forbidden}
end
