defmodule Ritmica.Scheduling.PublicSessions do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{OrganizationStorage, Repo}
  alias Ritmica.Scheduling.{Calendar, Session}

  defdelegate window_forms(actor, org, branch, list_forms),
    to: Ritmica.Scheduling.Windows,
    as: :public_forms

  defdelegate window_slots(actor, org, branch, service, people, dates, form),
    to: Ritmica.Scheduling.Windows,
    as: :slots

  defdelegate explain_window(actor, org, branch, person, service, start, form),
    to: Ritmica.Scheduling.Windows,
    as: :explain

  def selected_session(org, %{"session_id" => id}) do
    Repo.one(
      from(s in Session,
        join: series in Ritmica.Scheduling.Series,
        on: series.id == s.series_id and series.kind == :group,
        where: s.organization_id == ^org and s.id == ^id,
        select: map(s, [:starts_at, :branch_id, :service_id, :performer_id])
      )
    )
  end

  def selected_session(_, _), do: nil

  def online(org, id) do
    Repo.one(
      from(s in Session,
        where:
          s.organization_id == ^org and s.id == ^id and
            s.series_id in subquery(group_series_ids()) and
            is_nil(s.cancelled_at) and s.public_booking_mode == :online,
        select: map(s, [:branch_id, :service_id, :performer_id])
      )
    )
  end

  def session_rows(org, branch, first, last, offers, now, show_phone?) do
    {left, _} = Calendar.bounds(first, branch)
    {_, right} = Calendar.bounds(last, branch)
    by_pair = Map.new(offers, &{{&1.service.id, &1.performer.id}, &1})
    modes = if show_phone?, do: [:online, :phone], else: [:online]

    query =
      from(s in Session,
        as: :session,
        where:
          s.series_id in subquery(group_series_ids()) and s.organization_id == ^org and
            s.branch_id == ^branch.id and
            s.starts_at >= ^left and s.starts_at < ^right and is_nil(s.cancelled_at) and
            s.public_booking_mode in ^modes and
            not exists(
              from(i in Ritmica.Payments.ShiftItem, where: i.session_id == parent_as(:session).id)
            )
      )

    rows =
      for {session, taken} <- Repo.all(Session.with_seat_count(query)),
          offer = by_pair[{session.service_id, session.performer_id}],
          Calendar.in_booking_window?(session.starts_at, branch, now) do
        %{
          session_id: session.id,
          local_date: Calendar.local_date(session.starts_at, branch),
          starts_at: session.starts_at,
          ends_at: session.ends_at,
          service_id: session.service_id,
          service_name: offer.service[:public_name] || offer.service.name,
          price_ceiling_minor: if(offer[:inherits_price], do: offer.service[:price_max_minor]),
          performer_id: session.performer_id,
          performer_name: offer.performer.name,
          price_minor: offer.price_minor,
          currency: offer.currency,
          duration_minutes: DateTime.diff(session.ends_at, session.starts_at, :minute),
          buffer_before_minutes: session.buffer_before_minutes,
          buffer_after_minutes: session.buffer_after_minutes,
          time_zone: branch.time_zone,
          cancellation_notice_minutes: branch.cancellation_notice_minutes,
          booking_mode: session.public_booking_mode,
          capacity: session.capacity,
          remaining: session.capacity - taken
        }
      end

    Ritmica.Visits.Relations.rows(
      rows,
      :public_sessions,
      {:location, branch.id},
      :session,
      & &1.session_id
    )
  end

  def branches_with_sessions(_, [], _, _), do: []

  def branches_with_sessions(org, branches, offers, modes) do
    now = DateTime.utc_now()
    pairs = MapSet.new(offers, &{&1.branch.id, &1.service.id, &1.performer.id})

    case OrganizationStorage.run(org, fn ->
           {:ok,
            Repo.all(
              from(s in Session,
                as: :session,
                where:
                  s.series_id in subquery(group_series_ids()) and s.organization_id == ^org and
                    s.branch_id in ^branches and
                    s.starts_at >= ^now and is_nil(s.cancelled_at) and
                    s.public_booking_mode in ^modes and
                    not exists(
                      from(i in Ritmica.Payments.ShiftItem,
                        where: i.session_id == parent_as(:session).id
                      )
                    ),
                distinct: true,
                select: {s.branch_id, s.service_id, s.performer_id}
              )
            )}
         end) do
      {:ok, candidates} ->
        for {branch, _, _} = candidate <- candidates, MapSet.member?(pairs, candidate), do: branch

      _ ->
        []
    end
  end

  defp group_series_ids,
    do: from(s in Ritmica.Scheduling.Series, where: s.kind == :group, select: s.id)
end
