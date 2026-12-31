defmodule Ritmica.Scheduling.AttendanceFacts do
  @moduledoc "Session capacity, operator activity and cancellation history for report cards."
  import Ecto.Query
  require Ritmica.VisitFacts
  alias Ritmica.{Repo, VisitFacts}
  alias Ritmica.Scheduling.{Booking, Event, Series, Session, ReportFacts}

  def group_starts(b, left, right) do
    from(s in Session,
      where:
        s.organization_id == ^b.organization_id and s.branch_id == ^b.id and
          is_nil(s.cancelled_at) and s.starts_at >= ^left and s.starts_at < ^right,
      select: {s.id, s.starts_at, s.performer_id}
    )
  end

  def recorded(b, left, right) do
    from(v in Booking,
      where:
        v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
          v.inserted_at >= ^left and v.inserted_at < ^right and not is_nil(v.actor_id) and
          not v.payment_hold,
      select: {v.id, v.actor_id, v.inserted_at}
    )
    |> Repo.all()
  end

  def marks(b, left, right) do
    from(e in Event,
      join: v in Booking,
      on: v.organization_id == e.organization_id and v.id == e.booking_id,
      where:
        e.organization_id == ^b.organization_id and v.branch_id == ^b.id and
          not is_nil(e.actor_id) and
          e.kind in [:completed, :no_show, :attendance_changed, :attendance_corrected] and
          e.inserted_at >= ^left and e.inserted_at < ^right,
      select: {e.id, e.actor_id, e.inserted_at}
    )
    |> Repo.all()
  end

  def group_capacity(b, left, right) do
    occupied =
      from(v in VisitFacts.counted(Booking),
        where:
          v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            not is_nil(v.session_id) and v.status in [:confirmed, :completed, :no_show],
        group_by: v.session_id,
        select: %{id: v.session_id, seats: sum(v.seats)}
      )

    from(s in Session,
      left_join: o in subquery(occupied),
      on: o.id == s.id,
      where:
        s.series_id in subquery(
          from(series in Ritmica.Scheduling.Series,
            where: series.kind == :group,
            select: series.id
          )
        ) and
          s.organization_id == ^b.organization_id and s.branch_id == ^b.id and
          is_nil(s.cancelled_at) and s.starts_at >= ^left and s.starts_at < ^right,
      select:
        {s.id, s.starts_at, type(coalesce(o.seats, 0), :integer),
         coalesce(s.attendance_capacity, s.capacity)}
    )
  end

  def group_changes(cohort) do
    cancellations =
      from(v in VisitFacts.counted(cohort),
        join: e in Event,
        on:
          e.organization_id == v.organization_id and e.booking_id == v.id and e.kind == :cancelled,
        where: not is_nil(v.session_id) and v.status == :cancelled,
        group_by: [v.organization_id, v.session_id],
        select: %{
          org: v.organization_id,
          session: v.session_id,
          first: min(e.inserted_at),
          count: count(v.id, :distinct)
        }
      )

    from(v in VisitFacts.counted(Booking),
      join: c in subquery(cancellations),
      on: c.org == v.organization_id and c.session == v.session_id,
      join: s in Session,
      on: s.id == v.session_id and s.organization_id == v.organization_id,
      where: is_nil(s.cancelled_at),
      group_by: [s.id, s.starts_at, s.attendance_capacity, s.capacity, c.count, c.first],
      select:
        {s.id, s.starts_at, c.count,
         filter(count(v.id), v.inserted_at > c.first and is_nil(v.rescheduled_from_id)),
         type(
           coalesce(filter(sum(v.seats), v.status in [:confirmed, :completed, :no_show]), 0),
           :integer
         ), coalesce(s.attendance_capacity, s.capacity)}
    )
    |> Repo.all()
  end

  def replacement_sales(cancelled) do
    changes =
      from(e in Event,
        where: e.kind == :cancelled,
        group_by: [e.organization_id, e.booking_id],
        select: %{id: e.booking_id, org: e.organization_id, time: max(e.inserted_at)}
      )

    Repo.all(
      from(v in cancelled,
        join: e in subquery(changes),
        on: e.id == v.id and e.org == v.organization_id,
        left_join: sale in Booking,
        on:
          is_nil(v.session_id) and sale.organization_id == v.organization_id and
            sale.branch_id == v.branch_id and sale.performer_id == v.performer_id and
            sale.id != v.id and is_nil(sale.session_id) and
            sale.status in [:confirmed, :completed, :no_show] and not sale.payment_hold and
            sale.inserted_at >= e.time and sale.starts_at < v.ends_at and
            sale.ends_at > v.starts_at,
        select:
          {{v.id, v.starts_at, v.ends_at, v.session_id, v.price_minor, v.currency, e.time},
           {sale.id, sale.starts_at, sale.ends_at}}
      )
    )
  end

  def completed_groups(branches, days, org, now) do
    from(s in ReportFacts.sessions(branches, days),
      where:
        s.series_id in subquery(
          from(series in Series, where: series.kind == :group, select: series.id)
        ) and
          s.organization_id == ^org and is_nil(s.cancelled_at) and s.ends_at <= ^now
    )
  end

  def courses(org, by_course) do
    Repo.all(
      from(c in Series,
        where: c.organization_id == ^org and c.id in subquery(by_course),
        order_by: [c.name, c.id],
        select: {c.name, c.id}
      )
    )
  end

  def attendance(query, org) do
    session_ids = from(s in query, select: s.id)

    from(b in VisitFacts.attended(Booking),
      where: b.organization_id == ^org and b.session_id in subquery(session_ids),
      group_by: b.session_id,
      select: %{session_id: b.session_id, visits: count()}
    )
  end

  def course_names(org) do
    from(s in Series,
      where: s.organization_id == ^org,
      select: %{id: s.id, organization_id: s.organization_id, name: s.name}
    )
  end

  def attended(org, ids, finish) do
    from(v in VisitFacts.attended(Booking),
      where: v.organization_id == ^org and v.branch_id in ^ids and v.starts_at <= ^finish
    )
  end

  def with_trainer(org, ids, finish) do
    from(v in attended(org, ids, finish),
      left_join: g in Session,
      on: g.organization_id == v.organization_id and g.id == v.session_id
    )
  end

  def public_origins(org) do
    from(v in Booking,
      where: v.organization_id == ^org and v.source in [:guest, :customer],
      select: map(v, [:id, :organization_id, :inserted_at, :branch_id])
    )
  end

  def funnel_visits(org, ids) do
    from(v in VisitFacts.counted(Booking),
      where: v.organization_id == ^org and v.branch_id in ^ids,
      select: %{
        id: v.id,
        organization_id: v.organization_id,
        customer_id: v.customer_id,
        branch_id: v.branch_id,
        attended: VisitFacts.credited(v, ^DateTime.utc_now())
      }
    )
  end
end
