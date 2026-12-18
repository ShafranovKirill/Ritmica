defmodule Ritmica.Reports.GroupAttendance do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Reports.Finance

  alias Ritmica.Repo
  alias Ritmica.Reports.Directory.Performer
  alias Ritmica.Reports.Timeline
  alias Ritmica.Scheduling.AttendanceFacts

  def read(member, branches, days, filters) do
    org = member.organization_id
    now = DateTime.utc_now()

    completed =
      AttendanceFacts.completed_groups(branches, days, org, now)

    by_course = from(s in completed, distinct: true, select: s.series_id)
    by_trainer = from(s in completed, distinct: true, select: s.performer_id)
    detail? = filters[:detail] == :groups

    courses =
      if detail? do
        AttendanceFacts.courses(org, by_course)
      else
        []
      end

    trainers =
      if detail? do
        Repo.all(
          from(p in Performer,
            where: p.organization_id == ^org and p.id in subquery(by_trainer),
            order_by: [p.name, p.id],
            select: {p.name, p.id}
          )
        )
      else
        []
      end

    course = if detail?, do: filters[:course]
    trainer = if detail?, do: filters[:trainer]

    if allowed?(courses, course) and allowed?(trainers, trainer) do
      sessions = filter_sessions(completed, course, trainer)

      {:ok,
       %{
         summary: totals(sessions, org),
         courses: courses,
         trainers: trainers,
         detail: if(detail?, do: details(sessions, org, filters))
       }}
    else
      {:error, :not_found}
    end
  end

  defp allowed?(_, nil), do: true
  defp allowed?(options, id), do: Enum.any?(options, &(elem(&1, 1) == id))

  defp filter_sessions(query, course, trainer) do
    query = if course, do: from(s in query, where: s.series_id == ^course), else: query
    if trainer, do: from(s in query, where: s.performer_id == ^trainer), else: query
  end

  defp attendance(query, org) do
    AttendanceFacts.attendance(query, org)
  end

  defp totals(sessions, org) do
    Repo.one(
      from(s in sessions,
        left_join: a in subquery(attendance(sessions, org)),
        on: a.session_id == s.id,
        select: %{
          completed: count(),
          closed: count(s.attendance_capacity),
          seats: coalesce(sum(s.attendance_capacity), 0),
          visits: coalesce(sum(a.visits) |> filter(not is_nil(s.attendance_capacity)), 0)
        }
      )
    )
    |> Map.update!(:visits, &Finance.minor_integer/1)
    |> Map.update!(:seats, &Finance.minor_integer/1)
  end

  defp details(sessions, org, filters) do
    direction = Timeline.direction(filters)

    page =
      from(s in Timeline.timeline(sessions, filters),
        limit: ^Timeline.page_limit()
      )

    rows =
      Repo.all(
        from(s in subquery(page),
          join: c in subquery(AttendanceFacts.course_names(org)),
          on: c.id == s.series_id and c.organization_id == ^org,
          join: p in Performer,
          on: p.id == s.performer_id and p.organization_id == ^org,
          left_join: a in subquery(attendance(page, org)),
          on: a.session_id == s.id,
          order_by: [{^direction, s.starts_at}, {^direction, s.id}],
          select: %{
            id: s.id,
            branch_id: s.branch_id,
            starts_at: s.starts_at,
            course: c.name,
            performer_id: p.id,
            trainer: p.name,
            seats: s.attendance_capacity,
            visits: coalesce(a.visits, 0)
          }
        )
      )

    {rows, next} = Timeline.page(rows, &{&1.starts_at, &1.id})
    %{rows: rows, next: next}
  end
end
