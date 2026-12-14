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
        do: terms(offer, session)
  end

  def open(_, _, _, _, _), do: []

  def lock(%{schedule_mode: :pro} = branch, offer, starts) do
    branch
    |> scoped()
    |> where(
      [s],
      s.performer_id == ^offer.performer_id and s.service_id == ^offer.service_id and
        s.starts_at == ^starts
    )
    |> then(fn q -> from(s in q, lock: fragment("FOR NO KEY UPDATE OF ?", s)) end)
    |> Repo.one()
  end

  def lock(_, _, _), do: nil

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
