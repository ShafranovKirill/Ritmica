defmodule Ritmica.Reports.Analytics do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Reports.Summary
  alias Ritmica.Scheduling.ReportFacts

  alias Ritmica.{Access, Blocks, CRM, Repo}
  alias Ritmica.Reports.{Audiences, Finance, GroupAttendance, Renewals}
  alias Ritmica.LocalTime, as: Calendar

  import Ritmica.Reports.Timeline

  def read(actor, org, scope, start, stop, filters \\ %{}) do
    action = if match?({:branch, _}, scope), do: :reports, else: :network_reports

    snapshot(fn ->
      Access.run_in_block(
        actor,
        org,
        action,
        :reports_and_payroll,
        fn member ->
          renewals? = action == :network_reports and Blocks.enabled?(org, :passes_and_gift_cards)
          filters = Map.put(filters, :show_renewals, renewals?)

          with :ok <- CRM.staff_manager(member),
               :ok <- detail_access(action, member, filters[:detail]),
               {:ok, days} <- Ritmica.ReportMetrics.validate_period(start, stop),
               {:ok, branches} <- branches(member, scope) do
            Ritmica.Reports.Relations.rows(
              branches,
              :report_locations,
              {:company, org},
              :location
            )

            report(member, branches, days, filters)
          end
        end
      )
    end)
  end

  # Drill-downs can expose a customer list or visit rows, unlike aggregate totals.
  defp detail_access(:network_reports, member, detail)
       when detail in [:audience, :visits, :cancelled, :revenue] do
    action = if detail == :audience, do: :network_customers, else: :network_records
    if Ritmica.Permissions.available?(member, action), do: :ok, else: {:error, :forbidden}
  end

  defp detail_access(_, _, _), do: :ok

  @doc false
  def snapshot(fun) do
    if Repo.in_transaction?() or Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox do
      fun.()
    else
      Repo.transact(fn ->
        Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        fun.()
      end)
    end
  rescue
    error in Postgrex.Error ->
      if error.postgres[:code] == :serialization_failure,
        do: {:error, :report_changed},
        else: reraise(error, __STACKTRACE__)
  end

  defp branches(member, {:branch, id}) do
    with {:ok, branch} <- ReportFacts.branch(member, id),
         do: {:ok, [branch]}
  end

  defp branches(member, {:network, ids}),
    do:
      Summary.select_branches(
        ReportFacts.branches(member),
        ids
      )

  defp report(member, branches, days, %{detail: detail} = filters) when not is_nil(detail) do
    base = %{branches: Enum.map(branches, &%{branch_id: &1.id}), totals: nil}

    case detail do
      :groups ->
        with {:ok, groups} <- GroupAttendance.read(member, branches, days, filters),
             do: {:ok, Map.put(base, :groups, groups)}

      :audience ->
        {:ok, Map.put(base, :audience, Audiences.read(member, branches, days, filters))}

      :renewals ->
        with {:ok, renewals} <- Renewals.read(member, branches, days, filters),
             do: {:ok, Map.put(base, :renewals, renewals)}

      :utilization ->
        {:ok, Map.merge(base, utilization_details(branches, days, filters))}

      _ ->
        {:ok, Map.put(base, :detail, details(member, branches, days, filters))}
    end
  end

  defp report(_, branches, days, %{compact: true}), do: {:ok, overview(branches, days)}

  defp report(member, branches, days, filters) do
    with {:ok, groups} <- GroupAttendance.read(member, branches, days, filters),
         {:ok, renewals} <- Renewals.read(member, branches, days, filters) do
      extra = %{
        groups: groups,
        services: popular_services(member, branches, days),
        audience: Audiences.read(member, branches, days, filters),
        renewals: renewals
      }

      {:ok, Map.merge(overview(branches, days), extra)}
    end
  end

  defp popular_services(member, branches, days) do
    visits = branches |> ReportFacts.visits(days) |> Ritmica.VisitFacts.counted()

    Repo.all(
      from(b in visits,
        join: service in Ritmica.Reports.Directory.Service,
        on: service.id == b.service_id and service.organization_id == b.organization_id,
        where: b.organization_id == ^member.organization_id,
        group_by: [service.id, service.name],
        order_by: [desc: count(b.id), asc: service.name, asc: service.id],
        limit: 10,
        select: %{
          name: service.name,
          visits: count(b.id),
          completed: filter(count(b.id), b.status == :completed),
          cancelled: filter(count(b.id), b.status == :cancelled)
        }
      )
    )
  end

  defp utilization_details(branches, days, filters) do
    rows =
      Enum.flat_map(branches, fn branch ->
        {left, right} = Summary.bounds(days, branch)

        daily =
          Map.new(Summary.utilization_by_day(branch, days, left, right), fn {day,
                                                                             {scheduled, occupied}} ->
            {day,
             %{
               day: day,
               branch_id: branch.id,
               visits: %{},
               revenue: %{},
               scheduled_us: scheduled,
               occupied_us: occupied
             }}
          end)

        period(daily, days)
      end)

    {visible, next} =
      rows
      |> Enum.sort_by(&day_cursor/1, direction(filters))
      |> after_day(filters[:cursor], direction(filters))
      |> Enum.take(page_limit())
      |> page(fn row -> {DateTime.new!(row.day, ~T[00:00:00]), row.branch_id} end)

    %{detail: %{rows: visible, next: next}, totals: Summary.totals(rows)}
  end

  defp day_cursor(row), do: {Date.to_gregorian_days(row.day), row.branch_id}

  defp after_day(rows, {at, branch_id}, direction) do
    cursor = {Date.to_gregorian_days(DateTime.to_date(at)), branch_id}

    if direction == :asc,
      do: Enum.drop_while(rows, &(day_cursor(&1) <= cursor)),
      else: Enum.drop_while(rows, &(day_cursor(&1) >= cursor))
  end

  defp after_day(rows, _, _), do: rows

  defp overview(branches, days) do
    previous = Date.range(Date.add(days.first, -Enum.count(days)), Date.add(days.first, -1))
    combined = Date.range(previous.first, days.last)

    rows =
      Enum.map(branches, fn branch ->
        points = daily(branch, combined)
        {branch, period(points, days), period(points, previous)}
      end)

    current = Enum.map(rows, fn {branch, current, _} -> summary(current, branch) end)
    prior = Enum.map(rows, fn {branch, _, prior} -> summary(prior, branch) end)

    %{
      branches: current,
      totals: Summary.totals(current),
      previous: Summary.totals(prior),
      previous_days: previous,
      sources: counts(Enum.flat_map(rows, fn {_, current, _} -> current end), :sources),
      points: points(rows, days)
    }
  end

  defp daily(branch, days) do
    {left, right} = Summary.bounds(days, branch)
    cohort = ReportFacts.cohort(branch, left, right)

    visits =
      from(b in Ritmica.VisitFacts.counted(cohort),
        select: %{
          day:
            fragment("timezone(?, ? AT TIME ZONE 'UTC')::date", ^branch.time_zone, b.starts_at),
          source: b.source,
          status: b.status
        }
      )

    counts =
      Repo.all(
        from(b in subquery(visits),
          group_by: [b.day, b.source, b.status],
          select: {b.day, b.source, b.status, count()}
        )
      )
      |> Enum.group_by(&elem(&1, 0))

    revenue = Finance.by_visit(cohort, branch.time_zone)
    utilization = Summary.utilization_by_day(branch, days, left, right)

    Map.new(days, fn day ->
      daily_visits = Map.get(counts, day, [])
      {scheduled, occupied} = Map.fetch!(utilization, day)

      {day,
       %{
         day: day,
         visits:
           Enum.reduce(daily_visits, %{}, fn {_, _, status, n}, acc ->
             Map.update(acc, status, n, &(&1 + n))
           end),
         sources:
           Enum.reduce(daily_visits, %{}, fn {_, source, _, n}, acc ->
             Map.update(acc, source, n, &(&1 + n))
           end),
         revenue: Map.get(revenue, day, %{}),
         scheduled_us: scheduled,
         occupied_us: occupied
       }}
    end)
  end

  # Carry fractional minutes within each period, so the displayed points add up to
  # the same whole-minute totals as the existing branch report.
  defp period(points, days) do
    {rows, _} =
      Enum.map_reduce(days, {0, 0}, fn day, {scheduled, occupied} ->
        row = Map.fetch!(points, day)
        {minutes, scheduled} = minutes(scheduled, row.scheduled_us)
        {busy, occupied} = minutes(occupied, row.occupied_us)

        {Map.merge(row, %{scheduled_minutes: minutes, occupied_minutes: busy}),
         {scheduled, occupied}}
      end)

    rows
  end

  defp minutes(carry, us), do: {div(carry + us, 60_000_000), rem(carry + us, 60_000_000)}

  defp summary(points, branch) do
    points
    |> Summary.totals()
    |> Map.merge(%{branch_id: branch.id, time_zone: branch.time_zone})
  end

  defp counts(rows, key) do
    Enum.reduce(rows, %{}, fn row, acc ->
      Map.merge(acc, Map.fetch!(row, key), fn _, a, b -> a + b end)
    end)
  end

  defp points(rows, days) do
    daily =
      rows
      |> Enum.flat_map(fn {_, current, _} -> current end)
      |> Enum.group_by(& &1.day)

    daily? = Date.diff(days.last, days.first) < 31

    days
    |> Enum.chunk_by(fn day ->
      if daily?, do: day, else: Date.beginning_of_week(day)
    end)
    |> Enum.map(fn chunk ->
      chunk
      |> Enum.flat_map(&Map.get(daily, &1, []))
      |> Summary.totals()
      |> Map.merge(%{first: hd(chunk), last: List.last(chunk)})
    end)
  end

  defp details(member, branches, days, %{detail: detail} = filters)
       when detail in [:visits, :cancelled, :revenue] do
    query = ReportFacts.visits(branches, days)

    query =
      case detail do
        :revenue -> Finance.with_revenue(query)
        :cancelled -> from(b in Ritmica.VisitFacts.counted(query), where: b.status == :cancelled)
        :visits -> visit_slice(Ritmica.VisitFacts.counted(query), filters)
      end

    rows =
      from(b in timeline(query, filters),
        limit: ^page_limit(),
        left_join: c in subquery(Ritmica.Customers.scoped_customers(member)),
        on: c.id == b.customer_id,
        select: map(b, [:id, :branch_id, :starts_at, :status, :source]),
        select_merge: %{customer_id: c.id, customer_name: c.name, customer_branch_id: c.branch_id}
      )
      |> Repo.all()

    {rows, next} = page(rows, &{&1.starts_at, &1.id})

    revenue =
      if detail == :revenue do
        ids = Enum.map(rows, & &1.id)
        Finance.by_visit(from(b in query, where: b.id in ^ids), :booking)
      else
        %{}
      end

    %{rows: Enum.map(rows, &Map.put(&1, :revenue, Map.get(revenue, &1.id, %{}))), next: next}
  end

  defp details(_, _, _, _), do: nil

  defp visit_slice(query, filters) do
    Enum.reduce([:status, :source], query, fn key, query ->
      case filters[key] do
        nil -> query
        value -> from(b in query, where: field(b, ^key) == ^value)
      end
    end)
  end

  def local_time(at, branch), do: DateTime.shift_zone!(at, branch.time_zone)

  def today(branch), do: Calendar.local_date(DateTime.utc_now(), branch)
end
