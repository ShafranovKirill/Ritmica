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

        {:ok, %{series: series, service: service.name, dates: dates}}
      end
    end)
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
