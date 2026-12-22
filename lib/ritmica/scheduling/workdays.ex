defmodule Ritmica.Scheduling.Workdays do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Access
  alias Ritmica.Audit
  alias Ritmica.Repo
  alias Ritmica.Command
  alias Ritmica.Scheduling.Calendar
  alias Ritmica.Scheduling.Occupancy
  alias Ritmica.Scheduling.OnlineHours
  alias Ritmica.Scheduling.Projection
  alias Ritmica.Scheduling.Rule
  alias Ritmica.Scheduling.Scope

  def list_rules(actor, org, branch_id, performer_id) when is_integer(performer_id) do
    scoped_schedule(actor, org, branch_id, performer_id, :read, fn branch ->
      list_branch_rules(branch, performer_id)
    end)
  end

  def save_rule(actor, org, branch_id, performer_id, attrs, id \\ nil)
      when is_integer(performer_id) and is_map(attrs) and (is_nil(id) or is_integer(id)) do
    scoped_schedule(actor, org, branch_id, performer_id, :write, fn branch ->
      with {:ok, old} <- find_rule(org, branch.id, performer_id, id),
           {:ok, rule} <- Repo.insert_or_update(Rule.changeset(old, attrs)),
           :ok <-
             Projection.invalidate_rules(
               if(old.id, do: [old, rule], else: [rule]),
               branch.schedule_mode
             ),
           {:ok, _} <- Audit.record(actor, org, "schedule_rule.saved", rule.id) do
        {:ok, rule}
      end
    end)
  end

  def delete_rule(actor, org, branch_id, performer_id, id)
      when is_integer(performer_id) and is_integer(id) do
    scoped_schedule(actor, org, branch_id, performer_id, :write, fn branch ->
      with {:ok, rule} <- find_rule(org, branch.id, performer_id, id),
           {:ok, _} <- Repo.delete(rule),
           :ok <- Projection.invalidate_rules([rule], branch.schedule_mode),
           {:ok, _} <- Audit.record(actor, org, "schedule_rule.deleted", rule.id) do
        {:ok, rule}
      end
    end)
  end

  def change_workdays(actor, org, branch, performer, operation, days, shifts, breaks)
      when operation in [:add, :edit, :remove] do
    days = Enum.uniq(days)

    with true <- days != [] and length(days) <= 62 and Enum.all?(days, &is_struct(&1, Date)),
         true <- operation != :edit or length(days) == 1,
         :ok <- validate_working_hours(operation, shifts, breaks) do
      manage_workdays(actor, org, branch, performer, fn branch, rules ->
        with true <-
               Enum.all?(days, fn day ->
                 Calendar.working(branch, day, rules) == [] == (operation == :add)
               end),
             {:ok, _} <-
               replace_workdays(actor, branch, performer, rules, days, operation, shifts, breaks),
             true <- bookings_fit?(branch, performer, rules, days) do
          {:ok, :saved}
        else
          false -> {:error, :workday_conflict}
          error -> error
        end
      end)
    else
      false -> {:error, :invalid_workdays}
      {:error, _} = error -> error
    end
  end

  def apply_workday_plan(actor, org, branch, performer, changes, shifts, breaks,
        expected_rules: expected_rules,
        replace: replace?
      ) do
    case apply_workday_plans(
           actor,
           org,
           branch,
           %{performer => expected_rules},
           changes,
           shifts,
           breaks,
           replace: replace?
         ) do
      {:error, {:performer_plan, _performer, _date, reason}} -> {:error, reason}
      result -> result
    end
  end

  def apply_workday_plans(actor, org, branch, expected_by_performer, changes, shifts, breaks,
        replace: replace?
      ) do
    with true <- valid_plan?(changes),
         true <- map_size(expected_by_performer) > 0,
         :ok <- validate_working_hours(plan_operation(changes), shifts, breaks) do
      days = Enum.map(changes, &elem(&1, 0))

      Repo.transact(fn ->
        expected_by_performer
        |> Enum.sort_by(&elem(&1, 0))
        |> run_workday_changes(fn {performer, expected_rules} ->
          result =
            manage_workdays(actor, org, branch, performer, fn branch, rules ->
              with :ok <- validate_plan_dates(branch, days),
                   :ok <- check_workday_plan(branch, rules, expected_rules, days, replace?),
                   {:ok, _} <-
                     replace_planned_days(
                       actor,
                       branch,
                       performer,
                       rules,
                       changes,
                       shifts,
                       breaks
                     ) do
                case booking_conflict_day(branch, performer, rules, days) do
                  nil -> {:ok, :saved}
                  day -> {:error, {:workday_conflict, day}}
                end
              end
            end)

          case result do
            {:error, {reason, %Date{} = day}} ->
              {:error, {:performer_plan, performer, day, reason}}

            {:error, reason} ->
              {:error, {:performer_plan, performer, nil, reason}}

            success ->
              success
          end
        end)
      end)
    else
      false -> {:error, :invalid_workdays}
      {:error, _} = error -> error
    end
  end

  def planned_workday?(branch, rules, day) do
    Calendar.effective_rules(rules, day) != [] or Calendar.working(branch, day, rules) != []
  end

  def set_online_hours(actor, org, branch, performer, day, minutes, range \\ {0, 1440})

  def set_online_hours(actor, org, branch, performer, %Date{} = day, minutes, {from, to} = range)
      when is_integer(from) and is_integer(to) and from >= 0 and from < to and to <= 1440 do
    manage_workdays(actor, org, branch, performer, fn branch, rules ->
      windows =
        Ritmica.Scheduling.Window.overlapping(branch, [performer], Calendar.bounds(day, branch))

      allowed = MapSet.new(OnlineHours.working_minutes(branch, day, rules, windows))

      if Enum.all?(minutes, &(&1 >= from and &1 < to and MapSet.member?(allowed, &1))) do
        with {:ok, entry} <-
               OnlineHours.put(branch, performer, day, Enum.sort(Enum.uniq(minutes)), range),
             {:ok, _} <- Audit.record(actor, org, "schedule.online_hours_saved", entry.id) do
          {:ok, entry}
        end
      else
        {:error, :invalid_workdays}
      end
    end)
  end

  def set_online_hours(_, _, _, _, _, _, _), do: {:error, :invalid_workdays}

  defp manage_workdays(actor, org, branch, performer, change) do
    Access.run_locked(actor, org, :edit_schedule, "FOR SHARE", fn _member ->
      scoped_schedule(actor, org, branch, performer, :write, fn branch ->
        with {:ok, rules} <- list_branch_rules(branch, performer), do: change.(branch, rules)
      end)
    end)
  end

  defp validate_working_hours(:remove, _, _), do: :ok

  defp validate_working_hours(_, shifts, breaks) do
    bounds = Enum.map(shifts, &workday_interval/1)

    conflict =
      bounds
      |> Enum.with_index()
      |> Enum.find_value(fn {{start, finish}, index} ->
        if Enum.any?(Enum.take(bounds, index), fn {left, right} ->
             start < right and left < finish
           end),
           do: index
      end)

    cond do
      conflict != nil ->
        {:error, {:overlapping_shift, conflict}}

      bounds != [] and
          Enum.all?(breaks, fn times ->
            {start, finish} = workday_interval(times)
            Enum.any?(bounds, fn {left, right} -> left <= start and finish <= right end)
          end) ->
        :ok

      true ->
        {:error, :invalid_workdays}
    end
  end

  defp workday_interval({from, to}) do
    {start, _} = Time.to_seconds_after_midnight(from)
    {finish, _} = Time.to_seconds_after_midnight(to)
    {start, if(finish > start, do: finish, else: finish + 86_400)}
  end

  defp replace_workdays(actor, branch, performer, rules, days, operation, shifts, breaks) do
    dated = Enum.filter(rules, &(&1.day in days))

    attrs =
      for day <- days, attrs <- workday_rules(day, operation, shifts, breaks), do: attrs

    persist_workday_rules(actor, branch, performer, dated, attrs)
  end

  defp valid_plan?(changes) do
    changes != [] and length(changes) <= 62 and
      Enum.all?(changes, fn
        {%Date{year: year}, kind} -> year in 1900..9999 and kind in [:working, :closed]
        _ -> false
      end) and
      length(Enum.uniq_by(changes, &elem(&1, 0))) == length(changes)
  end

  defp plan_operation(changes) do
    if Enum.any?(changes, &match?({_, :working}, &1)), do: :add, else: :remove
  end

  defp validate_plan_dates(branch, days) do
    today = Calendar.local_date(DateTime.utc_now(), branch)

    case Enum.find(days, &Date.before?(&1, today)) do
      nil -> :ok
      day -> {:error, {:past_workday, day}}
    end
  end

  defp check_workday_plan(branch, rules, expected, days, replace?) do
    dated = fn rules, day -> Enum.filter(rules, &(&1.day == day)) end

    changed? = fn day ->
      Calendar.effective_rules(rules, day) != Calendar.effective_rules(expected, day)
    end

    changed_selected_day =
      Enum.find(days, &(dated.(rules, &1) != dated.(expected, &1) or changed?.(&1)))

    changed_day =
      changed_selected_day ||
        days
        |> Enum.flat_map(&[Date.add(&1, -1), Date.add(&1, 1)])
        |> Enum.uniq()
        |> Enum.find(changed?)

    existing_day = if !replace?, do: Enum.find(days, &planned_workday?(branch, rules, &1))

    cond do
      changed_day ->
        {:error, {:workday_conflict, changed_day}}

      existing_day ->
        {:error, {:workday_replace_required, existing_day}}

      true ->
        :ok
    end
  end

  defp replace_planned_days(actor, branch, performer, rules, changes, shifts, breaks) do
    days = MapSet.new(changes, &elem(&1, 0))
    dated = Enum.filter(rules, &(MapSet.member?(days, &1.day) and is_nil(&1.class_series_id)))

    attrs =
      Enum.flat_map(changes, fn
        {day, :working} -> workday_rules(day, :add, shifts, breaks)
        {day, :closed} -> workday_rules(day, :remove, [], [])
      end)

    persist_workday_rules(actor, branch, performer, dated, attrs)
  end

  defp persist_workday_rules(actor, branch, performer, dated, attrs) do
    org = branch.organization_id

    with {:ok, _} <-
           run_workday_changes(dated, &delete_rule(actor, org, branch.id, performer, &1.id)),
         do: run_workday_changes(attrs, &save_rule(actor, org, branch.id, performer, &1))
  end

  defp workday_rules(day, :remove, _, _), do: [%{kind: :closed, day: day}]

  defp workday_rules(day, _, shifts, breaks) do
    for {kind, intervals} <- [shift: shifts, break: breaks],
        {starts, ends} <- intervals,
        do: %{kind: kind, day: day, starts_at: starts, ends_at: ends}
  end

  defp run_workday_changes(items, action) do
    Enum.reduce_while(items, {:ok, :saved}, fn item, acc ->
      case action.(item) do
        {:ok, _} -> {:cont, acc}
        error -> {:halt, error}
      end
    end)
  end

  defp bookings_fit?(branch, performer, old, days) do
    is_nil(booking_conflict_day(branch, performer, old, days))
  end

  defp booking_conflict_day(branch, performer, old, days) do
    {:ok, current} = list_branch_rules(branch, performer)
    affected = MapSet.new(days ++ Enum.map(days, &Date.add(&1, 1)))
    {first, _} = Calendar.bounds(Enum.min(affected, Date), branch)
    {_, last} = Calendar.bounds(Enum.max(affected, Date), branch)

    windows = Ritmica.Scheduling.Window.overlapping(branch, [performer], {first, last})

    Repo.all(
      from(o in Occupancy,
        where:
          o.branch_id == ^branch.id and o.performer_id == ^performer and o.active and
            o.starts_at < ^last and o.ends_at > ^first,
        select: {o.starts_at, o.ends_at},
        order_by: o.starts_at
      )
    )
    |> Enum.find_value(fn span ->
      with true <- Calendar.fits?(branch, span, &Calendar.working(branch, &1, old, windows)),
           %Date{} = day <- booking_outside_schedule(branch, span, current, windows) do
        if day in days, do: day, else: Date.add(day, -1)
      else
        _ -> nil
      end
    end)
  end

  defp booking_outside_schedule(branch, {starts, ends}, rules, windows) do
    first = Calendar.local_date(starts, branch)
    last = Calendar.local_date(DateTime.add(ends, -1, :microsecond), branch)

    Enum.find(Date.range(first, last), fn day ->
      {left, right} = Calendar.bounds(day, branch)
      clipped = {Enum.max([starts, left], DateTime), Enum.min([ends, right], DateTime)}
      not Calendar.fits?(branch, clipped, &Calendar.working(branch, &1, rules, windows))
    end)
  end

  def list_branch_rules(branch, performer) do
    {:ok, Map.get(rules_by_performer(branch, [performer]), performer, [])}
  end

  def rules_by_performer(_, []), do: %{}

  def rules_by_performer(branch, ids) do
    Repo.all(
      from(r in Rule,
        where:
          r.organization_id == ^branch.organization_id and r.branch_id == ^branch.id and
            r.performer_id in ^ids,
        order_by: r.id
      )
    )
    |> Enum.group_by(& &1.performer_id)
  end

  def add_workdays(actor, org, branch, performer, days, %Time{} = starts, %Time{} = ends) do
    manage_workdays(actor, org, branch, performer, fn branch, rules ->
      if days == [] or Time.compare(starts, ends) != :lt do
        {:error, :invalid_workdays}
      else
        with dates = Enum.uniq(days),
             true <-
               Enum.all?(
                 dates,
                 &(is_struct(&1, Date) and Calendar.workday_available?(rules, &1))
               ) do
          changes = Enum.flat_map(dates, &workday_changes(rules, &1, starts, ends))

          Enum.reduce_while(changes, {:ok, []}, fn attrs, {:ok, ids} ->
            case save_rule(actor, org, branch.id, performer, attrs) do
              {:ok, rule} -> {:cont, {:ok, [rule.id | ids]}}
              error -> {:halt, error}
            end
          end)
        else
          false -> {:error, :day_unavailable}
          error -> error
        end
      end
    end)
  end

  defp workday_changes(rules, day, starts, ends) do
    effective = Calendar.effective_rules(rules, day)

    covered? =
      Enum.any?(effective, fn rule ->
        rule.kind == :shift and Time.compare(rule.starts_at, starts) != :gt and
          (Time.compare(rule.ends_at, ends) != :lt or
             Time.compare(rule.ends_at, rule.starts_at) != :gt)
      end)

    if covered? do
      []
    else
      # The first dated shift overrides weekday rules. Retain the inherited hours and breaks.
      inherited =
        for rule <- effective,
            rule.weekday,
            do: %{day: day, kind: rule.kind, starts_at: rule.starts_at, ends_at: rule.ends_at}

      [%{day: day, kind: :shift, starts_at: starts, ends_at: ends} | inherited]
    end
  end

  def add_break(actor, org, branch_id, performer, day, starts, ends, key) do
    Access.run_locked(actor, org, :edit_schedule, "FOR SHARE", fn _member ->
      scoped_schedule(actor, org, branch_id, performer, :write, fn branch ->
        Command.run(
          org,
          "journal_break",
          key,
          {actor, branch_id, performer, day, starts, ends},
          fn ->
            with [from] <- Calendar.local_times(day, starts, branch),
                 [to] <- Calendar.local_times(day, ends, branch),
                 true <- DateTime.before?(from, to),
                 true <-
                   Calendar.fits?(branch, {from, to}, &Calendar.free(branch, performer, &1)),
                 {:ok, rule} <-
                   save_rule(actor, org, branch_id, performer, %{
                     kind: :break,
                     day: day,
                     starts_at: starts,
                     ends_at: ends
                   }) do
              {:ok, [rule.id]}
            else
              {:error, _} = error -> error
              _ -> {:error, :break_unavailable}
            end
          end,
          &{:ok, &1}
        )
      end)
    end)
  end

  def cancel_break(actor, org, branch_id, performer, %Date{} = day, interval) do
    manage_workdays(actor, org, branch_id, performer, fn branch, rules ->
      with {:ok, occurrences} <- Calendar.break_occurrences(branch, day, rules, interval) do
        run_workday_changes(occurrences, &cancel_break_occurrence(actor, &1))
      end
    end)
  end

  defp cancel_break_occurrence(actor, {%Rule{day: nil} = rule, day}) do
    exception = %Rule{
      organization_id: rule.organization_id,
      branch_id: rule.branch_id,
      performer_id: rule.performer_id,
      source_rule_id: rule.id
    }

    with {:ok, skipped} <- Repo.insert(Rule.changeset(exception, %{kind: :skip_break, day: day})),
         :ok <- Projection.invalidate_rules([skipped]),
         {:ok, _} <- Audit.record(actor, rule.organization_id, "schedule.break_skipped", rule.id) do
      {:ok, skipped}
    end
  end

  defp cancel_break_occurrence(actor, {rule, _day}),
    do: delete_rule(actor, rule.organization_id, rule.branch_id, rule.performer_id, rule.id)

  defp scoped_schedule(actor, org, branch_id, performer_id, mode, fun) do
    action = if mode == :write, do: :edit_schedule, else: :schedule

    Access.run(actor, org, action, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id),
           true <-
             Scope.performer_allowed?(member, performer_id) and
               Scope.assigned?(branch, performer_id) do
        Scope.lock_performers(org, [performer_id], mode)

        if Scope.performer_allowed?(member, performer_id),
          do: fun.(branch),
          else: {:error, :not_found}
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp find_rule(org, branch_id, performer_id, nil),
    do: {:ok, %Rule{organization_id: org, branch_id: branch_id, performer_id: performer_id}}

  defp find_rule(org, branch_id, performer_id, id),
    do:
      Access.found(
        Repo.get_by(Rule,
          organization_id: org,
          branch_id: branch_id,
          performer_id: performer_id,
          id: id
        )
      )
end
