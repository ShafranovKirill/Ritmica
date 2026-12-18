defmodule Ritmica.Scheduling.ReportFacts do
  @moduledoc "Branch-scoped visit queries and daily occupancy intervals for reports."
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Scheduling.{Booking, Calendar, Occupancy, Rule, Scope, Session, Window}

  def branches(member), do: Repo.all(Scope.with_schedule_mode(Access.branches(member)))
  def branch(member, id), do: Scope.branch(member, member.organization_id, id)

  def personal_scope(member, branch_id) do
    query = from(p in Scope.performers(member), select: map(p, [:id, :name]))

    with performer when not is_nil(performer) <- Repo.one(query),
         {:ok, branch} <- Access.branch(member, branch_id),
         true <- Scope.assigned?(branch, performer.id) do
      {:ok, branch, performer}
    else
      nil -> {:error, :staff_profile_required}
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def cohort(branch, left, right) do
    from(b in Booking,
      where:
        b.organization_id == ^branch.organization_id and b.branch_id == ^branch.id and
          b.starts_at >= ^left and b.starts_at < ^right
    )
  end

  @doc false
  def personal_intervals(branch, days, left, right) do
    first = Date.add(days.first, -1)

    rules =
      Repo.all(
        from(r in Rule,
          where:
            r.organization_id == ^branch.organization_id and
              r.branch_id == ^branch.id and
              (not is_nil(r.weekday) or (r.day >= ^first and r.day <= ^days.last))
        )
      )
      |> Enum.group_by(& &1.performer_id)

    groups = Window.group_intervals(branch, {left, right})

    # In managed studios a scheduled class reserves the instructor for the group.
    # Legacy studios historically included class intervals in the working day.
    group_windows =
      if branch.schedule_mode, do: Enum.map(groups, &%{&1 | kind: :closed}), else: groups

    local = Window.overlapping(branch, :all, {left, right})
    performers = Enum.uniq(Map.keys(rules) ++ Enum.map(local, & &1.performer_id))

    other_branches =
      if branch.schedule_mode && performers != [] do
        Repo.all(
          from(o in Occupancy,
            where:
              o.organization_id == ^branch.organization_id and o.performer_id in ^performers and
                o.branch_id != ^branch.id and o.active and o.starts_at < ^right and
                o.ends_at > ^left,
            select: %{
              kind: :closed,
              performer_id: o.performer_id,
              starts_at: o.starts_at,
              ends_at: o.ends_at
            }
          )
        )
      else
        []
      end

    windows =
      (local ++ group_windows ++ other_branches)
      |> Enum.group_by(& &1.performer_id)

    performers = (Map.keys(rules) ++ Map.keys(windows)) |> Enum.uniq()

    occupied =
      Repo.all(
        from(o in Occupancy,
          as: :occupancy,
          where:
            o.organization_id == ^branch.organization_id and
              o.branch_id == ^branch.id and o.active and o.starts_at < ^right and
              o.ends_at > ^left and
              (exists(
                 from(b in Booking,
                   where:
                     b.occupancy_id == parent_as(:occupancy).id and
                       b.status in [:confirmed, :completed, :no_show] and not b.payment_hold
                 )
               ) or
                 exists(
                   from(s in Session,
                     join: b in Booking,
                     on: b.session_id == s.id,
                     where:
                       s.occupancy_id == parent_as(:occupancy).id and
                         b.status in [:confirmed, :completed, :no_show] and
                         not b.payment_hold
                   )
                 ))
        )
      )
      |> Enum.reduce(%{}, fn row, acc ->
        first_day = Ritmica.LocalTime.local_date(max_datetime(row.starts_at, left), branch)

        last_day =
          Ritmica.LocalTime.local_date(
            DateTime.add(min_datetime(row.ends_at, right), -1, :microsecond),
            branch
          )

        interval =
          {DateTime.to_unix(row.starts_at, :microsecond),
           DateTime.to_unix(row.ends_at, :microsecond)}

        Enum.reduce(Date.range(first_day, last_day), acc, fn day, by_day ->
          Map.update(by_day, {row.performer_id, day}, [interval], &[interval | &1])
        end)
      end)

    for day <- days, into: %{} do
      rows =
        for performer <- performers,
            {a, b} <-
              Calendar.working(
                branch,
                day,
                Map.get(rules, performer, []),
                Map.get(windows, performer, [])
              ) do
          used =
            for {x, y} <- Map.get(occupied, {performer, day}, []),
                l = max(a, x),
                r = min(b, y),
                l < r,
                do: {l, r}

          {performer, {a, b}, used}
        end

      {day, rows}
    end
  end

  defp min_datetime(a, b), do: if(DateTime.before?(a, b), do: a, else: b)
  defp max_datetime(a, b), do: if(DateTime.before?(a, b), do: b, else: a)

  defp bounded(branches, days, schema) do
    ranges =
      Enum.reduce(branches, dynamic(false), fn branch, ranges ->
        {left, _} = Ritmica.LocalTime.bounds(days.first, branch)
        {_, right} = Ritmica.LocalTime.bounds(days.last, branch)

        dynamic(
          [row],
          ^ranges or
            (row.branch_id == ^branch.id and row.starts_at >= ^left and row.starts_at < ^right)
        )
      end)

    from(row in schema, where: ^ranges)
  end

  def visits(branches, days), do: bounded(branches, days, Booking)
  def sessions(branches, days), do: bounded(branches, days, Session)

  def staff_visits(branches, days, org, ids) do
    from(b in visits(branches, days),
      left_join: s in Session,
      on: s.organization_id == b.organization_id and s.id == b.session_id,
      where: b.organization_id == ^org and coalesce(s.performer_id, b.performer_id) in ^ids
    )
  end

  def customer_history(org) do
    from(b in Booking, where: b.organization_id == ^org and not is_nil(b.customer_id))
    |> Ritmica.VisitFacts.attended()
  end

  def group_vacancies(b, l, right) do
    counts =
      from(v in Ritmica.VisitFacts.counted(Booking),
        where:
          v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            not is_nil(v.session_id) and v.status in [:confirmed, :completed, :no_show],
        group_by: v.session_id,
        select: %{id: v.session_id, taken: sum(v.seats)}
      )

    Repo.all(
      from(s in Session,
        left_join: c in subquery(counts),
        on: c.id == s.id,
        where:
          s.organization_id == ^b.organization_id and s.branch_id == ^b.id and
            is_nil(s.cancelled_at) and s.starts_at >= ^l and s.starts_at < ^right,
        select:
          {s.service_id, s.starts_at,
           coalesce(s.attendance_capacity, s.capacity) - type(coalesce(c.taken, 0), :integer)}
      )
    )
  end

  def attended_during(b, l, right) do
    from(v in Ritmica.VisitFacts.attended(Booking),
      where:
        v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
          v.starts_at < ^right and v.ends_at > ^l
    )
  end

  def attended_before?(b, right) do
    Repo.exists?(
      from(v in Ritmica.VisitFacts.attended(Booking),
        where:
          v.organization_id == ^b.organization_id and v.branch_id == ^b.id and
            v.starts_at < ^right and v.starts_at <= ^DateTime.utc_now()
      )
    )
  end

  def nightly_ids(org) do
    org |> nightly_branches() |> select([b], b.id) |> Repo.all()
  end

  def nightly_branch(org, id) do
    org
    |> nightly_branches()
    |> where([b], b.id == ^id)
    |> Scope.with_schedule_mode()
    |> Repo.one()
  end

  defp nightly_branches(org) do
    ^org = Repo.organization_id()

    Ritmica.Organizations.Directory.schedule_locations(org)
  end

  def first_day(b) do
    earliest =
      for schema <- [Booking, Session, Window],
          at =
            Repo.one(
              from(v in schema,
                where: v.organization_id == ^b.organization_id and v.branch_id == ^b.id,
                select: min(v.starts_at)
              )
            ),
          not is_nil(at),
          do: Ritmica.LocalTime.local_date(at, b)

    Enum.min([Ritmica.LocalTime.local_date(b.inserted_at, b) | earliest], Date)
  end
end
