defmodule Ritmica.Scheduling.Groups do
  @moduledoc "Staff projections and commands for class series and individual sessions."
  import Ecto.Query

  alias Ritmica.{Access, Repo, Scheduling, ShiftCancellations}
  alias Ritmica.Catalog.{Performer, Service}
  alias Ritmica.Scheduling.{Calendar, Command, Journal, Scope, Series, Session}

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
             on: series.id == s.series_id,
             join: trainer in Performer,
             on: trainer.id == s.performer_id,
             group_by: [series.id, trainer.id],
             select: %{
               id: s.id,
               starts_at: s.starts_at,
               course: series.name,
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

  def list(actor, org, branch_id, day) do
    Access.run_in_block(actor, org, :groups, :group_classes, fn member ->
      with :ok <- manager(member),
           {:ok, branch} <- Access.branch(member, branch_id) do
        {left, _} = Calendar.bounds(day, branch)
        {right, _} = Calendar.bounds(Date.add(day, 7), branch)

        rows =
          Repo.all(
            from(s in Session,
              join: series in Series,
              on: series.id == s.series_id,
              join: p in Performer,
              on: p.id == s.performer_id,
              where: s.branch_id == ^branch.id and s.starts_at >= ^left and s.starts_at < ^right,
              order_by: [s.starts_at, s.id],
              select: %{series: series, session: s, trainer: p.name}
            )
          )

        counts =
          Repo.all(
            from(s in Session,
              where: s.series_id in ^Enum.map(rows, & &1.series.id),
              group_by: s.series_id,
              select: {s.series_id, count(s.id)}
            )
          )
          |> Map.new()

        {:ok,
         rows
         |> Enum.group_by(& &1.series.id)
         |> Enum.map(fn {id, dates} ->
           row =
             Enum.find(
               dates,
               &(is_nil(&1.session.cancelled_at) and
                   DateTime.compare(&1.session.starts_at, DateTime.utc_now()) != :lt)
             ) || hd(dates)

           Map.put(row, :count, Map.fetch!(counts, id))
         end)
         |> Enum.sort_by(&{DateTime.to_unix(&1.session.starts_at, :microsecond), &1.session.id})}
      end
    end)
  end

  def series(actor, org, branch_id, id) do
    Access.run_in_block(actor, org, :groups, :group_classes, fn member ->
      with :ok <- manager(member),
           {:ok, _} <- Access.branch(member, branch_id),
           {:ok, series} <-
             Access.found(Repo.get_by(Series, organization_id: org, branch_id: branch_id, id: id)),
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

        ids = Enum.map(dates, & &1.session.id)

        participants =
          Repo.all(
            from(b in Ritmica.Scheduling.Booking,
              where: b.session_id in ^ids and b.status in [:confirmed, :completed],
              order_by: b.id,
              select: {b.session_id, b.seats}
            )
          )
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

        dates =
          Enum.map(
            dates,
            &Map.put(&1, :seats, Enum.sum(Map.get(participants, &1.session.id, [])))
          )

        {:ok, %{series: series, service: service.name, dates: dates}}
      end
    end)
  end

  def change_session(actor, org, branch_id, id, start, capacity, expected)
      when is_struct(start, DateTime) and capacity in 1..2_147_483_647 do
    Access.run_in_block(
      actor,
      org,
      :edit_groups,
      :group_classes,
      fn member ->
        with :ok <- manager(member),
             {:ok, branch} <- Scope.branch(member, org, branch_id),
             [session] <- Session.lock_many(org, [id]),
             true <-
               session.branch_id == branch.id and is_nil(session.cancelled_at) and
                 is_nil(session.attendance_closed_at),
             true <-
               DateTime.after?(session.starts_at, DateTime.utc_now()) and
                 DateTime.after?(start, DateTime.utc_now()) and
                 not ShiftCancellations.session_closing?(id),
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
             :ok <- move_session_time(actor, branch, member, session, rows, start),
             {:ok, updated} <-
               Repo.update(
                 Ecto.Changeset.change(session,
                   capacity: capacity,
                   starts_at: start,
                   ends_at:
                     DateTime.add(
                       start,
                       DateTime.diff(session.ends_at, session.starts_at, :microsecond),
                       :microsecond
                     )
                 )
               ),
             {:ok, _} <- Ritmica.Audit.record(actor, org, "class_session.changed", id, branch_id) do
          {:ok, updated}
        else
          {:error, _} = error -> error
          _ -> {:error, :stale_selection}
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def session_revision(session, rows),
    do: {session.updated_at, Enum.map(rows, &{&1.id, &1.revision})}

  defp move_session_time(_actor, _branch, _member, %{starts_at: start}, _rows, start), do: :ok

  defp move_session_time(actor, branch, member, session, rows, start) do
    alias Ritmica.Scheduling.{Event, Occupancy, Projection}

    finish =
      DateTime.add(
        start,
        DateTime.diff(session.ends_at, session.starts_at, :microsecond),
        :microsecond
      )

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
           Scheduling.session_time_available?(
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

  def set_public_booking_mode(actor, org, branch, session_id, mode)
      when mode in [:online, :phone, :hidden] do
    Access.run_in_block(actor, org, :edit_groups, :group_classes, fn member ->
      with :ok <- manager(member),
           {:ok, %Session{branch_id: ^branch}} <-
             Scheduling.note_target(member, :session, session_id),
           [session] <- Session.lock_many(org, [session_id]),
           true <- is_nil(session.cancelled_at),
           {:ok, session} <-
             Repo.update(Ecto.Changeset.change(session, public_booking_mode: mode)),
           {:ok, _} <- Ritmica.Audit.record(actor, org, "class_session.booking_mode", session.id) do
        {:ok, session}
      else
        false -> {:error, :invalid_transition}
        [] -> {:error, :not_found}
        {:ok, %Session{}} -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def session(actor, org, branch_id, id) do
    Access.run_in_block(actor, org, :groups, :group_classes, fn member ->
      with {:ok, branch} <- Access.branch(member, branch_id),
           {:ok, %Session{branch_id: ^branch_id}} <- Scheduling.note_target(member, :session, id),
           {session, seats} <-
             Repo.one(Session.with_seat_count(from(s in Session, where: s.id == ^id))),
           true <- Scope.performer_allowed?(member, session.performer_id),
           {:ok, series} <- Access.found(Repo.get(Series, session.series_id)),
           {:ok, service} <- Access.found(Repo.get(Service, session.service_id)),
           {:ok, trainer} <- Access.found(Repo.get(Performer, session.performer_id)) do
        {:ok,
         %{
           session: session,
           series: series,
           service: service.name,
           trainer: trainer.name,
           remaining: session.capacity - seats,
           participants: Journal.session_participants(member, session.id),
           closing?: is_nil(session.cancelled_at) and ShiftCancellations.session_closing?(id),
           can_book?: Calendar.in_booking_window?(session.starts_at, branch, DateTime.utc_now()),
           can_cancel?: Access.bulk_cancellation?(member)
         }}
      else
        {:ok, %Session{}} -> {:error, :not_found}
        false -> {:error, :not_found}
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def create(actor, org, branch, service, attrs, key) do
    Access.run_in_block(actor, org, :edit_groups, :group_classes, fn member ->
      with :ok <- manager(member),
           {:ok, _} <- Access.branch(member, branch) do
        Command.run(
          org,
          "create_class_series",
          key,
          {actor, branch, service, attrs},
          fn ->
            with {:ok, %{series: series}} <-
                   Scheduling.create_series(actor, org, branch, service, attrs),
                 do: {:ok, [series.id]}
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  def add(actor, org, series, specs, key) do
    Access.run_in_block(actor, org, :edit_groups, :group_classes, fn member ->
      with :ok <- manager(member),
           {:ok, _} <- Scheduling.note_target(member, :series, series) do
        Command.run(
          org,
          "add_class_dates",
          key,
          {actor, series, specs},
          fn ->
            with {:ok, sessions} <- Scheduling.add_sessions(actor, org, series, specs),
                 do: {:ok, Enum.map(sessions, & &1.id)}
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  def replace(actor, org, series, selection, trainer) do
    Access.run_in_block(actor, org, :edit_groups, :group_classes, fn _ ->
      Scheduling.replace_trainer(actor, org, series, selection, trainer)
    end)
  end

  defp manager(%{role: role}) when role in [:admin, :owner], do: :ok
  defp manager(_), do: {:error, :forbidden}
end
