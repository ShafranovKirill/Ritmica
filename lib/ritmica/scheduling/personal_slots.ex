defmodule Ritmica.Scheduling.PersonalSlots do
  @moduledoc false

  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Scheduling.{Booking, Calendar, Series, Session}

  def open(%{schedule_mode: :pro} = branch, [_ | _] = offers, dates, now, public?) do
    by_pair = Map.new(offers, &{{&1.performer_id, &1.service_id}, &1})
    {from, _} = Calendar.bounds(dates.first, branch)
    {_, until} = Calendar.bounds(dates.last, branch)

    sessions =
      branch
      |> scoped()
      |> where([s], s.starts_at >= ^from and s.starts_at < ^until)
      |> where([s], s.performer_id in ^Enum.map(offers, & &1.performer_id))
      |> where([s], s.service_id in ^Enum.map(offers, & &1.service_id))
      |> where([s], not (^public?) or s.public_booking_mode == :online)
      |> where(
        [s],
        not exists(
          from(b in Booking,
            where: b.session_id == parent_as(:session).id and b.status in [:confirmed, :completed]
          )
        )
      )
      |> where(
        [s],
        not exists(
          from(i in Ritmica.Payments.ShiftItem, where: i.session_id == parent_as(:session).id)
        )
      )
      |> Repo.all()

    for session <- sessions,
        offer = by_pair[{session.performer_id, session.service_id}],
        Calendar.in_booking_window?(session.starts_at, branch, now),
        do: Map.put(terms(offer, session), :personal_session_id, session.id)
  end

  def open(_, _, _, _, _), do: []

  def matching_ids(branches, performers) do
    performers
    |> Enum.group_by(fn {request, _} -> request.branch_id end)
    |> Enum.flat_map(fn {branch_id, pairs} -> matching_branch_ids(branches[branch_id], pairs) end)
  end

  defp matching_branch_ids(%{schedule_mode: :pro} = branch, pairs) do
    keys =
      MapSet.new(
        for {request, performers} <- pairs, performer <- performers do
          slot_key(branch.id, performer, request.service_id, request.starts_at)
        end
      )

    {requests, performers} = Enum.unzip(pairs)
    starts = Enum.map(requests, & &1.starts_at)
    services = Enum.map(requests, & &1.service_id)

    candidates =
      branch
      |> scoped()
      |> where(
        [s],
        s.starts_at in ^starts and s.performer_id in ^List.flatten(performers) and
          s.service_id in ^services
      )
      |> select([s], {s.id, s.performer_id, s.service_id, s.starts_at})
      |> Repo.all()

    for {id, performer, service, starts_at} <- candidates,
        MapSet.member?(keys, slot_key(branch.id, performer, service, starts_at)),
        do: id
  end

  defp matching_branch_ids(_, _), do: []

  def by_time(sessions) do
    Map.new(sessions, fn {_, s} ->
      {slot_key(s.branch_id, s.performer_id, s.service_id, s.starts_at), s}
    end)
  end

  def slot_key(branch, performer, service, starts_at),
    do: {branch, performer, service, DateTime.to_unix(starts_at, :microsecond)}

  def terms(offer, session) do
    Map.merge(offer, %{
      starts_at: session.starts_at,
      ends_at: session.ends_at,
      duration_minutes: DateTime.diff(session.ends_at, session.starts_at, :minute),
      buffer_before_minutes: session.buffer_before_minutes,
      buffer_after_minutes: session.buffer_after_minutes
    })
  end

  defp scoped(branch) do
    from(s in Session,
      as: :session,
      join: series in Series,
      on: series.id == s.series_id,
      where:
        series.kind == :personal and s.organization_id == ^branch.organization_id and
          s.branch_id == ^branch.id and
          is_nil(s.cancelled_at) and is_nil(s.attendance_closed_at)
    )
  end
end
