defmodule Ritmica.Scheduling do
  @moduledoc "Branch schedules, group sessions and public or staff availability."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Repo, StaffPersonnel}
  alias Ritmica.Customers.Phone
  alias Ritmica.Identity.Membership
  alias Ritmica.Workplace.Credential

  alias Ritmica.Command

  alias Ritmica.Scheduling.{
    Calendar,
    Journal,
    Occupancy,
    OnlineHours,
    Offers,
    Projection,
    Recurrence,
    Rule,
    Scope,
    Series,
    Session
  }

  def work_schedule(actor, org, branch_id) do
    Access.run(actor, org, :schedule, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id) do
        assigned = schedule_performers(member, branch_id)

        people = Repo.all(assigned)

        rules =
          Repo.all(
            from(r in Rule,
              where:
                r.branch_id == ^branch_id and r.organization_id == ^org and
                  r.performer_id in subquery(select(assigned, [p], p.id))
            )
          )

        {:ok, {people, Enum.group_by(rules, & &1.performer_id)}}
      end
    end)
  end

  @doc "Find schedule performer IDs by contacts available to the organization owner."
  def work_schedule_contact_matches(actor, org, branch_id, search)
      when is_binary(search) and search != "" do
    phone_patterns = contact_phone_patterns(search)
    search = String.downcase(search)

    Access.run(actor, org, :schedule, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id),
           {:ok, _} <- Access.authorize(actor, org, :manage) do
        matching =
          from(p in schedule_performers(member, branch_id),
            left_join: credential in Credential,
            on: credential.account_id == p.account_id,
            left_join: personnel in StaffPersonnel,
            on: personnel.organization_id == p.organization_id and personnel.performer_id == p.id,
            left_join: membership in Membership,
            on:
              membership.organization_id == p.organization_id and
                membership.account_id == p.account_id and is_nil(personnel.id),
            left_join: membership_personnel in StaffPersonnel,
            on:
              membership_personnel.organization_id == p.organization_id and
                membership_personnel.membership_id == membership.id,
            where:
              fragment("strpos(lower(?), ?) > 0", credential.address, ^search) or
                fragment(
                  "regexp_replace(coalesce(?, ?), '[^0-9]', '', 'g') LIKE ANY(?)",
                  personnel.phone,
                  membership_personnel.phone,
                  type(^phone_patterns, {:array, :string})
                ),
            select: p.id
          )

        {:ok, MapSet.new(Repo.all(matching, log: false))}
      end
    end)
  end

  defp schedule_performers(member, branch_id) do
    from(p in Scope.performers(member),
      join: a in "performer_branches",
      on: a.organization_id == p.organization_id and a.performer_id == p.id,
      where: a.branch_id == ^branch_id and a.active and not p.archived and is_nil(p.dismissed_at),
      order_by: [p.name, p.id]
    )
  end

  defp contact_phone_patterns(search) do
    if Regex.match?(~r/\A[0-9+().\s-]+\z/u, search) do
      digits = String.replace(search, ~r/[^0-9]/, "")

      case Phone.normalize(search) do
        {:ok, "+" <> canonical} ->
          case digits do
            <<prefix, rest::binary-size(9)>> when prefix in [?7, ?8] ->
              if String.starts_with?(search, "+"),
                do: ["%#{canonical}%"],
                else: ["%#{canonical}%", "7#{rest}%"]

            _ ->
              ["%#{canonical}%"]
          end

        {:error, _} ->
          case {String.starts_with?(search, "+"), digits} do
            {_, ""} -> []
            {false, "8" <> rest} when byte_size(rest) in 1..9 -> ["%#{digits}%", "7#{rest}%"]
            {_, digits} -> ["%#{digits}%"]
          end
      end
    else
      []
    end
  end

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
           :ok <- Projection.invalidate_rules(if old.id, do: [old, rule], else: [rule]),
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
           :ok <- Projection.invalidate_rules([rule]),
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

  defp list_branch_rules(branch, performer) do
    {:ok,
     Repo.all(
       from(r in Rule,
         where: r.branch_id == ^branch.id and r.performer_id == ^performer,
         order_by: r.id
       )
     )}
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

  def availability(actor, org, branch_id, service_id, %Date{} = day, performer \\ :any) do
    Access.run(actor, org, :schedule, fn membership ->
      available(membership, org, branch_id, service_id, day, performer)
    end)
  end

  def reschedule_availability(actor, org, branch_id, booking_id, %Date{} = day, performer)
      when is_integer(booking_id) do
    Access.run(actor, org, :schedule, fn member ->
      case Journal.note_target(member, booking_id) do
        {:ok, %{status: :confirmed, payment_hold: false, occupancy_id: id} = booking}
        when is_integer(id) ->
          available(member, org, branch_id, booking.service_id, day, performer, id)

        _ ->
          {:error, :unavailable}
      end
    end)
  end

  def public_availability(
        slug,
        branch_id,
        service_id,
        %Date{} = day,
        performer \\ :any,
        scope \\ :public
      )
      when scope in [:public, :classic] do
    with {:ok, org} <- Scope.public_organization(slug) do
      Ritmica.OrganizationStorage.run(org.id, fn ->
        with :ok <- Scope.allow_public(org.id) do
          available(scope, org.id, branch_id, service_id, day, performer)
        end
      end)
    end
  end

  def preview_availability(org, branch, service, %Date{} = day, performer) do
    Ritmica.OrganizationStorage.run(org, fn ->
      available(:public, org, branch, service, day, performer)
    end)
  end

  defp available(scope, org, branch_id, service_id, day, performer, ignored \\ nil)

  defp available(scope, org, branch_id, service_id, day, performer, ignored)
       when is_integer(service_id) and (performer == :any or is_integer(performer)) do
    with {:ok, branch} <- Scope.branch(scope, org, branch_id) do
      branch = Ritmica.Catalog.Service.apply_policy(branch, service_id)
      now = DateTime.utc_now()

      if Date.diff(day, Calendar.local_date(now, branch)) in 0..branch.booking_horizon_days do
        offers = Offers.for_service(branch, service_id, performer, scope)
        Scope.lock_performers(org, Enum.map(offers, & &1.performer_id), :read)

        individual = Enum.reject(offers, &(&1.service_type == "group"))

        slots =
          if is_nil(ignored) and (scope == :classic or branch.schedule_mode != nil) do
            Ritmica.Scheduling.BookingWeek.service_slots(
              branch,
              individual,
              Date.range(day, day),
              now,
              not match?(%Membership{}, scope),
              performers_locked?: true
            )
          else
            Enum.flat_map(individual, &slots(branch, &1, day, now, ignored, scope))
          end
          |> Enum.sort_by(&{DateTime.to_unix(&1.starts_at, :microsecond), &1.performer_id})

        sessions =
          if scope == :classic, do: [], else: sessions(branch, service_id, day, offers, now)

        {:ok, %{slots: slots, sessions: sessions}}
      else
        {:ok, %{slots: [], sessions: []}}
      end
    end
  end

  defp available(_, _, _, _, _, _, _), do: {:error, :invalid_selection}

  defp slots(branch, offer, day, now, ignored, scope) do
    read = fn date ->
      if ignored,
        do: Calendar.free(branch, offer.performer_id, date, ignored),
        else: Projection.read(branch, offer.performer_id, date)
    end

    {left, right} = Calendar.bounds(day, branch)

    limits =
      {DateTime.add(left, -offer.buffer_before_minutes, :minute),
       DateTime.add(right, offer.duration_minutes + offer.buffer_after_minutes, :minute)}

    rules = Ritmica.Scheduling.Window.overlapping(branch, [offer.performer_id], limits)
    today = read.(day)

    if today == [] do
      []
    else
      minutes =
        if branch.schedule_mode != nil or match?(%Membership{}, scope),
          do: 0..1439//branch.booking_step_minutes,
          else: OnlineHours.minutes(branch, offer.performer_id, day)

      minutes
      |> Enum.flat_map(fn minute ->
        Calendar.local_times(day, Time.add(~T[00:00:00], minute, :minute), branch)
      end)
      |> Enum.concat(
        if branch.schedule_mode != nil or match?(%Membership{}, scope),
          do: Ritmica.Scheduling.Window.exact_starts(rules, branch, day),
          else: []
      )
      |> Enum.uniq_by(&DateTime.to_unix(&1, :microsecond))
      |> Enum.filter(fn start ->
        if branch.schedule_mode do
          Ritmica.Scheduling.Window.allowed_start?(
            branch,
            offer.performer_id,
            offer.service_id,
            start,
            now,
            rules,
            true
          )
        else
          Calendar.in_booking_window?(start, branch, now)
        end
      end)
      |> Enum.flat_map(fn starts_at ->
        ends_at = DateTime.add(starts_at, offer.duration_minutes, :minute)
        span = Calendar.occupied_span(starts_at, ends_at, offer)

        fits =
          Calendar.fits?(branch, span, fn
            ^day -> today
            adjacent -> read.(adjacent)
          end)

        if fits and
             Ritmica.Scheduling.Window.permits?(branch, rules, offer.service_id, starts_at, span),
           do: [Map.merge(offer, %{starts_at: starts_at, ends_at: ends_at})],
           else: []
      end)
    end
  end

  defp sessions(branch, service_id, day, offers, now) do
    {left, right} = Calendar.bounds(day, branch)
    by_performer = Map.new(offers, &{&1.performer_id, &1})

    query =
      from(s in Session,
        as: :session,
        where:
          s.series_id in subquery(
            from(series in Series, where: series.kind == :group, select: series.id)
          ),
        where:
          not exists(
            from(i in Ritmica.Payments.ShiftItem, where: i.session_id == parent_as(:session).id)
          ) and
            s.branch_id == ^branch.id and s.service_id == ^service_id and
            s.performer_id in ^Map.keys(by_performer) and s.starts_at >= ^left and
            s.starts_at < ^right and is_nil(s.cancelled_at) and
            s.public_booking_mode == :online
      )

    query = Session.with_seat_count(query)

    for {session, taken} <- Repo.all(query),
        Calendar.in_booking_window?(session.starts_at, branch, now) do
      Map.merge(by_performer[session.performer_id], %{
        session_id: session.id,
        series_id: session.series_id,
        starts_at: session.starts_at,
        ends_at: session.ends_at,
        duration_minutes: DateTime.diff(session.ends_at, session.starts_at, :minute),
        buffer_before_minutes: session.buffer_before_minutes,
        buffer_after_minutes: session.buffer_after_minutes,
        capacity: session.capacity,
        remaining: session.capacity - taken
      })
    end
  end

  def create_series(actor, org, branch_id, service_id, attrs)
      when is_integer(service_id) and is_map(attrs) do
    kind = Map.get(attrs, :kind, :group)

    with_series_write(actor, org, kind, fn member ->
      with :ok <- manage_series(member),
           {:ok, branch} <- Scope.branch(member, org, branch_id),
           :ok <- authorize_series_kind(branch, service_id, kind),
           {:ok, specs} <- weekly_specs(branch, attrs),
           :ok <- authorize_group_time(member, specs, kind),
           {:ok, series} <- save_series(branch, service_id, attrs),
           {:ok, sessions} <- insert_sessions(series, branch, specs),
           {:ok, _} <- Audit.record(actor, org, "class_series.created", series.id) do
        {:ok, %{series: series, sessions: sessions}}
      end
    end)
  end

  def create_work_schedule_session(actor, org, branch_id, service_id, name, spec) do
    spec =
      Map.merge(spec, %{capacity: 1, public_booking_mode: spec[:public_booking_mode] || :hidden})

    with_series_write(actor, org, :personal, fn member ->
      with :ok <- manage_series(member),
           {:ok, %{schedule_mode: :pro} = branch} <- Scope.branch(member, org, branch_id),
           :ok <- authorize_series_kind(branch, service_id, :personal),
           true <- Scope.performer_allowed?(member, spec.performer_id) || {:error, :forbidden},
           true <-
             Calendar.in_booking_window?(
               spec.starts_at,
               Ritmica.Catalog.Service.apply_policy(branch, service_id),
               DateTime.utc_now()
             ) || {:error, :invalid_time},
           {:ok, series} <- save_series(branch, service_id, %{name: name, kind: :personal}),
           {:ok, [session]} <-
             insert_sessions(series, branch, [spec], :branch_hours),
           {:ok, _} <- Audit.record(actor, org, "class_series.created", series.id) do
        {:ok, session}
      else
        {:ok, _branch} -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  def change_group_series(actor, org, branch_id, id, expected, operation, kind \\ :group)
      when is_integer(id) and is_binary(expected) do
    with_series_write(actor, org, kind, fn member ->
      with :ok <- manage_series(member),
           {:ok, %{schedule_mode: :pro} = branch} <- Scope.branch(member, org, branch_id),
           {:ok, series} <-
             Access.found(
               Repo.get_by(Series, organization_id: org, branch_id: branch_id, id: id, kind: kind)
             ),
           series <- Repo.one!(from(s in Series, where: s.id == ^series.id, lock: "FOR UPDATE")),
           :ok <- authorize_group_change(member, operation, kind),
           sessions =
             Repo.all(
               from(s in Session, where: s.series_id == ^id, order_by: s.id, lock: "FOR UPDATE")
             ),
           current_breaks = group_series_breaks(id),
           :ok <- lock_series_performers(org, sessions, current_breaks, operation),
           :ok <- verify_group_series(member, series, sessions, current_breaks, expected),
           :ok <- release_series_schedule(sessions, current_breaks),
           operation = preserve_personal_series_mode(series, sessions, operation),
           {:ok, result} <- apply_group_series(actor, branch, series, operation),
           {:ok, _} <- Audit.record(actor, org, group_series_audit(operation), id) do
        {:ok, result}
      else
        {:ok, _branch} -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp with_series_write(actor, org, :personal, fun),
    do: Access.run_locked(actor, org, :edit_schedule, "FOR SHARE", fun)

  defp with_series_write(actor, org, :group, fun),
    do: Access.run(actor, org, :edit_groups, fun)

  defp with_series_write(_, _, _, _), do: {:error, :forbidden}

  defp authorize_series_kind(%{schedule_mode: :pro}, service, kind) do
    type = if kind == :personal, do: "individual", else: "group"

    if Repo.exists?(
         from(s in Ritmica.Catalog.Service, where: s.id == ^service and s.service_type == ^type)
       ),
       do: :ok,
       else: {:error, :unavailable}
  end

  defp authorize_series_kind(_, _, :group), do: :ok
  defp authorize_series_kind(_, _, _), do: {:error, :forbidden}

  defp authorize_group_change(_, :delete, _), do: :ok

  defp authorize_group_change(member, {:edit, service, %{sessions: specs}, key}, kind)
       when is_integer(service) and is_binary(key) and is_list(specs) do
    now = DateTime.utc_now()

    if Enum.all?(specs, fn
         %{starts_at: %DateTime{} = start} -> DateTime.after?(start, now)
         _ -> false
       end),
       do: authorize_group_time(member, specs, kind),
       else: {:error, :invalid_sessions}
  end

  defp authorize_group_change(_, _, _), do: {:error, :invalid_sessions}

  defp group_series_audit(:delete), do: "class_series.deleted"
  defp group_series_audit({:edit, _, _, _}), do: "class_series.updated"

  def group_series_breaks(id),
    do: Repo.all(from(r in Rule, where: r.class_series_id == ^id, order_by: r.id))

  def group_series_revision(series, sessions, breaks) do
    sessions =
      sessions
      |> Enum.sort_by(& &1.id)
      |> Enum.map(
        &Map.take(&1, [
          :id,
          :starts_at,
          :ends_at,
          :performer_id,
          :capacity,
          :space_id,
          :public_booking_mode,
          :cancelled_at,
          :updated_at
        ])
      )

    breaks = Enum.map(breaks, &Map.take(&1, [:id, :updated_at]))

    payload =
      {Map.take(series, [:id, :service_id, :name, :comment, :updated_at]), sessions, breaks}

    payload |> Ritmica.Organizations.fingerprint() |> Base.encode16(case: :lower)
  end

  def group_series_protection(series, sessions, breaks) do
    ids = Enum.map(sessions, & &1.id)
    now = DateTime.utc_now()

    cond do
      series_booking_mode_protected?(series, sessions) ->
        :series_public_booking_protected

      Enum.any?(sessions, fn session ->
        session.cancelled_at || session.attendance_closed_at ||
            !DateTime.after?(session.starts_at, now)
      end) ||
        group_series_past_breaks?(series, breaks, now) ||
        Repo.exists?(from(b in Ritmica.Scheduling.Booking, where: b.session_id in ^ids)) ||
        Repo.exists?(
          from(n in Ritmica.Notes.Note, where: n.session_id in ^ids or n.series_id == ^series.id)
        ) ||
        Repo.exists?(from(c in Ritmica.Payments.ShiftCancellation, where: c.session_id in ^ids)) ||
          Repo.exists?(from(i in Ritmica.Payments.ShiftItem, where: i.session_id in ^ids)) ->
        :series_protected

      true ->
        nil
    end
  end

  defp series_booking_mode_protected?(%{kind: :personal}, sessions),
    do: length(Enum.uniq_by(sessions, & &1.public_booking_mode)) > 1

  defp series_booking_mode_protected?(_, sessions),
    do: Enum.any?(sessions, &(&1.public_booking_mode != :online))

  defp preserve_personal_series_mode(
         %Series{kind: :personal},
         [%Session{public_booking_mode: mode} | _],
         {:edit, service, attrs, key}
       ) do
    attrs =
      Map.update!(
        attrs,
        :sessions,
        &Enum.map(&1, fn spec -> Map.put(spec, :public_booking_mode, mode) end)
      )

    {:edit, service, attrs, key}
  end

  defp preserve_personal_series_mode(_, _, operation), do: operation

  defp group_series_past_breaks?(_, [], _), do: false

  defp group_series_past_breaks?(series, breaks, now) do
    branch = Repo.get!(Ritmica.Organizations.Branch, series.branch_id)

    Enum.any?(breaks, fn rule ->
      case Calendar.local_times(rule.day, rule.starts_at, branch) do
        [start] -> !DateTime.after?(start, now)
        _ -> true
      end
    end)
  end

  defp lock_series_performers(org, sessions, breaks, operation) do
    added =
      case operation do
        {:edit, _, attrs, _} -> Map.get(attrs, :sessions, []) ++ Map.get(attrs, :breaks, [])
        :delete -> []
      end

    Scope.lock_performers(org, Enum.map(sessions ++ breaks ++ added, & &1.performer_id), :write)
    :ok
  end

  defp verify_group_series(member, series, sessions, breaks, expected) do
    cond do
      group_series_revision(series, sessions, breaks) != expected ->
        {:error, :stale_selection}

      reason = group_series_protection(series, sessions, breaks) ->
        {:error, reason}

      breaks != [] && !Ritmica.Permissions.available?(member, :edit_schedule) ->
        {:error, :forbidden}

      true ->
        :ok
    end
  end

  defp release_series_schedule(sessions, breaks) do
    session_ids = Enum.map(sessions, & &1.id)
    rule_ids = Enum.map(breaks, & &1.id)
    occupancies = Enum.map(sessions, & &1.occupancy_id)
    Repo.delete_all(from(s in Session, where: s.id in ^session_ids))
    Repo.delete_all(from(r in Rule, where: r.id in ^rule_ids))
    {_, spans} = Repo.delete_all(from(o in Occupancy, where: o.id in ^occupancies, select: o))

    with :ok <- Projection.invalidate_rules(breaks),
         do: Projection.invalidate_spans(spans)
  end

  defp apply_group_series(_, _, series, :delete), do: Repo.delete(series)

  defp apply_group_series(actor, branch, series, {:edit, service, attrs, key}) do
    with :ok <- authorize_series_kind(branch, service, series.kind),
         {:ok, series} <- save_series_details(series, service, attrs, :update),
         :ok <- link_group_breaks(actor, branch, series, attrs, key),
         {:ok, sessions} <- insert_sessions(series, branch, attrs.sessions) do
      {:ok, %{series: series, sessions: sessions}}
    end
  end

  def link_group_breaks(actor, branch, series, %{breaks: [_ | _] = breaks}, key)
      when length(breaks) <= 104 do
    breaks
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {item, index}, :ok ->
      case add_break(
             actor,
             series.organization_id,
             branch.id,
             item.performer_id,
             item.day,
             item.start,
             item.end,
             "#{key}:break:#{index}"
           ) do
        {:ok, [id]} ->
          {1, _} =
            Repo.update_all(from(r in Rule, where: r.id == ^id),
              set: [class_series_id: series.id]
            )

          {:cont, :ok}

        {:error, :break_unavailable} ->
          {:halt, {:error, {:break_unavailable, item.day}}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  def link_group_breaks(_, _, _, %{breaks: [_ | _]}, _), do: {:error, :invalid_sessions}
  def link_group_breaks(_, _, _, _, _), do: :ok

  def add_sessions(actor, org, series_id, specs) when is_integer(series_id) do
    Access.run(actor, org, :edit_groups, fn member ->
      with :ok <- manage_series(member),
           {:ok, series} <-
             Access.found(Repo.get_by(Series, organization_id: org, id: series_id, kind: :group)),
           {:ok, branch} <- Scope.branch(member, org, series.branch_id),
           :ok <- lock_series(series),
           :ok <- authorize_group_time(member, specs),
           {:ok, sessions} <- insert_sessions(series, branch, specs),
           {:ok, _} <- Audit.record(actor, org, "class_series.sessions_added", series.id) do
        {:ok, sessions}
      end
    end)
  end

  def replace_trainer(actor, org, series_id, selection, performer_id)
      when is_integer(series_id) and is_integer(performer_id) do
    Access.run(actor, org, :edit_groups, fn member ->
      with :ok <- manage_series(member),
           {:ok, series} <-
             Access.found(Repo.get_by(Series, organization_id: org, id: series_id, kind: :group)),
           {:ok, branch} <- Scope.branch(member, org, series.branch_id),
           :ok <- lock_series(series),
           {:ok, sessions} <- selected_sessions(series, branch, selection),
           {:ok, updated} <- replace_sessions(actor, branch, sessions, performer_id),
           {:ok, _} <- Audit.record(actor, org, "class_series.trainer_replaced", series.id) do
        {:ok, updated}
      end
    end)
  end

  @doc false
  def note_target(member, :session, id) when is_integer(id) do
    with {:ok, session} <-
           Access.found(Repo.get_by(Session, organization_id: member.organization_id, id: id)),
         {:ok, _} <- Access.branch(member, session.branch_id),
         true <- Scope.performer_allowed?(member, session.performer_id) do
      {:ok, session}
    else
      _ -> {:error, :not_found}
    end
  end

  def note_target(member, :series, id) when is_integer(id) do
    with {:ok, series} <-
           Access.found(Repo.get_by(Series, organization_id: member.organization_id, id: id)),
         {:ok, _} <- Access.branch(member, series.branch_id),
         true <- series_allowed?(member, series) do
      {:ok, series}
    else
      _ -> {:error, :not_found}
    end
  end

  def note_target(_, _, _), do: {:error, :not_found}

  defp series_allowed?(%Membership{} = member, series) do
    ids = from(p in Scope.performers(member), select: p.id)

    not Ritmica.Permissions.own_only?(member) or
      Repo.exists?(
        from(s in Session, where: s.series_id == ^series.id and s.performer_id in subquery(ids))
      )
  end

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

  defp manage_series(%Membership{role: role}) when role in [:owner, :admin], do: :ok
  defp manage_series(_), do: {:error, :forbidden}

  defp weekly_specs(
         branch,
         %{
           weekly: %{first_day: day, time: time, count: count} = weekly,
           performer_id: performer
         } = attrs
       ) do
    with {:ok, starts} <-
           Recurrence.weekly(branch, day, time, count, Map.get(weekly, :every_weeks, 1)) do
      {:ok,
       Enum.map(
         starts,
         &Map.merge(
           %{starts_at: &1, performer_id: performer},
           Map.take(attrs, [:capacity, :space_id])
         )
       )}
    end
  end

  defp weekly_specs(_, %{sessions: sessions}), do: {:ok, sessions}
  defp weekly_specs(_, _), do: {:error, :invalid_sessions}

  defp save_series(branch, service_id, attrs) do
    series = %Series{
      organization_id: branch.organization_id,
      branch_id: branch.id,
      kind: Map.get(attrs, :kind, :group)
    }

    save_series_details(series, service_id, attrs, :insert)
  end

  defp save_series_details(series, service_id, attrs, operation) do
    series
    |> cast(Map.put(Map.take(attrs, [:name, :comment]), :service_id, service_id), [
      :name,
      :comment,
      :service_id
    ])
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
    |> validate_length(:comment, max: 1_000)
    |> foreign_key_constraint(:service_id, name: :class_series_service_id_fkey)
    |> then(fn changeset ->
      if operation == :insert, do: Repo.insert(changeset), else: Repo.update(changeset)
    end)
  end

  defp lock_series(series) do
    Repo.one!(from(s in Series, where: s.id == ^series.id, lock: "FOR NO KEY UPDATE"))
    :ok
  end

  defp insert_sessions(series, branch, specs, policy \\ :shifts)

  defp insert_sessions(series, branch, specs, policy)
       when is_list(specs) and length(specs) in 1..104 do
    specs =
      if Enum.any?(specs, &(is_map(&1) and not Map.has_key?(&1, :capacity))) do
        service = Repo.get!(Ritmica.Catalog.Service, series.service_id)

        Enum.map(specs, fn
          spec when is_map(spec) -> Map.put_new(spec, :capacity, service.capacity)
          spec -> spec
        end)
      else
        specs
      end

    if Enum.all?(
         specs,
         &(valid_session_spec?(&1) and (series.kind != :personal or &1.capacity == 1))
       ) do
      Scope.lock_performers(series.organization_id, Enum.map(specs, & &1.performer_id), :write)

      offers =
        Offers.for_service(branch, series.service_id, :any, :system, true)
        |> Map.new(&{&1.performer_id, &1})

      occupied =
        Enum.map(specs, fn spec ->
          if offer = offers[spec.performer_id] do
            Calendar.occupied_span(
              spec.starts_at,
              group_end(spec.starts_at, spec, offer),
              offer
            )
          end
        end)

      if Enum.any?(occupied, &is_nil/1) do
        {:error, :unavailable}
      else
        ids = Enum.map(specs, & &1.performer_id) |> Enum.uniq()
        left = occupied |> Enum.map(&elem(&1, 0)) |> Enum.min(DateTime)
        right = occupied |> Enum.map(&elem(&1, 1)) |> Enum.max(DateTime)

        windows =
          Ritmica.Scheduling.Window.overlapping(branch, ids, {left, right})
          |> Enum.group_by(& &1.performer_id)

        start_times = Enum.map(specs, & &1.starts_at)

        existing =
          Repo.exists?(
            from(s in Session, where: s.series_id == ^series.id and s.starts_at in ^start_times)
          )

        if existing or Enum.uniq(start_times) != start_times do
          {:error, :unavailable}
        else
          days =
            occupied
            |> Enum.flat_map(fn {a, b} ->
              Date.range(Calendar.local_date(a, branch), Calendar.local_date(b, branch))
              |> Enum.to_list()
            end)
            |> Enum.uniq()
            |> Enum.sort(Date)

          # Only load days touched by this batch, including the halo for buffers.
          free =
            days
            |> Enum.chunk_by(&Date.beginning_of_week/1)
            |> Enum.reduce(%{}, fn week, acc ->
              Map.merge(
                acc,
                Calendar.free_windows(branch, ids, Date.range(hd(week), List.last(week)))
              )
            end)

          insert_group_batch(
            series,
            branch,
            Enum.zip(specs, occupied),
            offers,
            windows,
            free,
            policy
          )
        end
      end
    else
      {:error, :invalid_sessions}
    end
  end

  defp insert_sessions(_, _, _, _), do: {:error, :invalid_sessions}

  @doc false
  def valid_session_spec?(%{starts_at: %DateTime{} = start, performer_id: p, capacity: c} = spec) do
    valid_end? =
      case spec[:ends_at] do
        nil -> true
        %DateTime{} = finish -> DateTime.diff(finish, start, :second) in 60..86_400
        _ -> false
      end

    is_integer(p) and is_integer(c) and c in 1..2_147_483_647 and valid_end? and
      spec[:public_booking_mode] in [nil, :online, :phone, :hidden]
  end

  def valid_session_spec?(_), do: false

  defp group_end(start, spec, offer),
    do: Calendar.utc(spec[:ends_at] || DateTime.add(start, offer.duration_minutes, :minute))

  defp authorize_group_time(member, specs, kind \\ :group)

  defp authorize_group_time(member, specs, kind) when is_list(specs) do
    if Enum.any?(specs, &(is_map(&1) and Map.get(&1, :open_group_time) == true)) and
         not (Ritmica.Permissions.available?(member, :edit_schedule) and
                (kind == :personal ||
                   Ritmica.Blocks.enabled?(member.organization_id, :group_classes))),
       do: {:error, :forbidden},
       else: :ok
  end

  defp authorize_group_time(_, _, _), do: {:error, :invalid_sessions}

  defp group_fits?(branch, service, spec, {left, right} = span, windows, free) do
    Ritmica.Scheduling.Window.permits?(windows, service, spec.starts_at, span) and
      (Calendar.fits?(branch, span, &Map.get(free, {spec.performer_id, &1}, [])) or
         (spec[:open_group_time] == true and
            group_extension?(branch, spec, left, right, windows)))
  end

  def session_time_available?(branch, session, start, span, allow_extension) do
    windows = Ritmica.Scheduling.Window.overlapping(branch, [session.performer_id], span)
    spec = %{performer_id: session.performer_id}

    Ritmica.Scheduling.Window.permits?(windows, session.service_id, start, span) and
      (Calendar.fits?(
         branch,
         span,
         &Calendar.free(branch, session.performer_id, &1, session.occupancy_id)
       ) or
         (allow_extension and
            group_extension?(branch, spec, elem(span, 0), elem(span, 1), windows)))
  end

  defp group_extension?(branch, spec, left, right, windows) do
    {:ok, rules} = list_branch_rules(branch, spec.performer_id)
    addition = %{starts_at: left, ends_at: right, kind: :open}

    Calendar.fits?(branch, {left, right}, fn day ->
      if spec[:override_day_off] == true or Calendar.workday_available?(rules, day),
        do: Calendar.working(branch, day, rules, [addition | windows]),
        else: []
    end)
  end

  defp insert_group_batch(series, branch, entries, offers, windows, free, policy) do
    conflicts =
      for {spec, span} <- entries,
          performer_windows = Map.get(windows, spec.performer_id, []),
          not session_fits?(
            policy,
            branch,
            series.service_id,
            spec,
            span,
            performer_windows,
            free
          ),
          do: spec.starts_at

    if conflicts != [] do
      {:error, {:unavailable, conflicts}}
    else
      spans =
        for {spec, {left, right}} <- entries,
            do: %{
              organization_id: series.organization_id,
              branch_id: branch.id,
              performer_id: spec.performer_id,
              starts_at: Calendar.utc(left),
              ends_at: Calendar.utc(right)
            }

      {_, reserved} = Repo.insert_all(Occupancy, spans, on_conflict: :nothing, returning: true)

      occupancy =
        Map.new(
          reserved,
          &{{&1.performer_id, DateTime.to_unix(&1.starts_at, :microsecond)}, &1.id}
        )

      now = DateTime.utc_now()

      rows =
        for {spec, {left, _}} <- entries do
          start = Calendar.utc(spec.starts_at)
          offer = Map.fetch!(offers, spec.performer_id)

          %{
            organization_id: series.organization_id,
            branch_id: branch.id,
            service_id: series.service_id,
            series_id: series.id,
            performer_id: spec.performer_id,
            capacity: spec.capacity,
            starts_at: start,
            ends_at: group_end(start, spec, offer),
            space_id: spec[:space_id],
            public_booking_mode: spec[:public_booking_mode] || :online,
            buffer_before_minutes: offer.buffer_before_minutes,
            buffer_after_minutes: offer.buffer_after_minutes,
            inserted_at: now,
            updated_at: now,
            occupancy_id: occupancy[{spec.performer_id, DateTime.to_unix(left, :microsecond)}]
          }
        end

      case for row <- rows, is_nil(row.occupancy_id), do: row.starts_at do
        [] ->
          with {:ok, rows} <-
                 Ritmica.Spaces.Availability.check(series.organization_id, rows, lock: true) do
            {_, sessions} = Repo.insert_all(Session, rows, returning: true)
            by_id = Map.new(sessions, &{&1.occupancy_id, &1})
            :ok = Projection.invalidate_spans(reserved)

            {:ok,
             Enum.map(rows, &Map.fetch!(by_id, &1.occupancy_id))
             |> Ritmica.Spaces.Availability.decorate()}
          end

        conflicts ->
          {:error, {:unavailable, conflicts}}
      end
    end
  end

  defp session_fits?(:branch_hours, branch, service, spec, span, windows, _free) do
    with true <- Ritmica.Scheduling.Window.permits?(windows, service, spec.starts_at, span),
         {:ok, rules} <- list_branch_rules(branch, spec.performer_id) do
      Calendar.manual_session_fits?(branch, span, rules)
    else
      _ -> false
    end
  end

  defp session_fits?(:shifts, branch, service, spec, span, windows, free),
    do: group_fits?(branch, service, spec, span, windows, free)

  defp selected_sessions(series, branch, {selection, expected}) when is_list(expected) do
    with {:ok, sessions} <- selected_sessions(series, branch, selection) do
      if Enum.sort(expected) == Enum.map(sessions, & &1.id),
        do: {:ok, sessions},
        else: {:error, :stale_selection}
    end
  end

  defp selected_sessions(series, branch, selection) do
    query =
      from(s in Session,
        where:
          s.series_id == ^series.id and s.starts_at > ^DateTime.utc_now() and
            is_nil(s.cancelled_at),
        order_by: s.id,
        lock: "FOR NO KEY UPDATE"
      )

    query =
      case selection do
        {:session, id} when is_integer(id) ->
          from(s in query, where: s.id == ^id)

        {:from, %Date{} = day} ->
          {starts_at, _} = Calendar.bounds(day, branch)
          from(s in query, where: s.starts_at >= ^starts_at)

        _ ->
          from(s in query, where: false)
      end

    case Repo.all(query) do
      [] ->
        {:error, :not_found}

      sessions ->
        if Enum.any?(sessions, &Ritmica.ShiftCancellations.session_closing?(&1.id)),
          do: {:error, :invalid_transition},
          else: {:ok, sessions}
    end
  end

  defp replace_sessions(actor, branch, sessions, performer_id) do
    ids = [performer_id | Enum.map(sessions, & &1.performer_id)]
    Scope.lock_performers(branch.organization_id, ids, :write)

    case Offers.for_service(branch, hd(sessions).service_id, performer_id, :system, true) do
      [offer] -> apply_each(sessions, &replace_session(actor, branch, &1, offer))
      [] -> {:error, :not_found}
    end
  end

  defp replace_session(_, _, %Session{performer_id: id} = session, %{performer_id: id}),
    do: {:ok, session, []}

  defp replace_session(actor, branch, session, %{performer_id: performer_id} = offer) do
    old = Repo.get!(Occupancy, session.occupancy_id)
    span = {old.starts_at, old.ends_at}

    with true <- fits?(branch, performer_id, span, session.service_id, session.starts_at),
         {:ok, updated} <-
           old
           |> change(performer_id: performer_id)
           |> exclusion_constraint(:performer_id, name: :performer_occupancies_no_overlap)
           |> Repo.update(mode: :savepoint),
         {:ok, session} <- session |> change(performer_id: performer_id) |> Repo.update(),
         :ok <- replace_participant_trainer(actor, session, offer) do
      {:ok, session, [old, updated]}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp replace_participant_trainer(actor, session, offer) do
    rows =
      Repo.all(
        from(b in Ritmica.Scheduling.Booking,
          where: b.session_id == ^session.id and b.status in [:confirmed, :completed],
          order_by: b.id,
          lock: "FOR UPDATE"
        )
      )

    Enum.reduce_while(rows, :ok, fn previous, :ok ->
      terms =
        Map.merge(previous.terms, %{
          "performer_id" => offer.performer_id,
          "performer_name" => offer.performer_name
        })

      with true <- previous.status == :confirmed and not previous.payment_hold,
           {:ok, b} <-
             Repo.update(change(previous, terms: terms)),
           :ok <- Ritmica.Passes.retime_group_visit(b),
           {:ok, _} <-
             Ritmica.Scheduling.Event.group_moved(previous, b, actor, "group_trainer_changed") do
        {:cont, :ok}
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp apply_each(items, fun) do
    results = Enum.map(items, &{&1, fun.(&1)})

    case for({item, {:error, _}} <- results, do: item.starts_at) do
      [] ->
        {sessions, spans} =
          Enum.unzip(for {_, {:ok, session, spans}} <- results, do: {session, spans})

        :ok = Projection.invalidate_spans(List.flatten(spans))
        {:ok, sessions}

      conflicts ->
        {:error, {:unavailable, conflicts}}
    end
  end

  def fits?(branch, performer_id, span, service_id, start) do
    Ritmica.Scheduling.Window.permits?(
      branch,
      Ritmica.Scheduling.Window.overlapping(branch, [performer_id], span),
      service_id,
      start,
      span
    ) and fits?(branch, performer_id, span)
  end

  @doc false
  def fits?(branch, performer_id, span),
    do: Calendar.fits?(branch, span, &Calendar.free(branch, performer_id, &1))

  def space_calendar(actor, org, branch, day, mode) do
    alias Ritmica.{OrganizationStorage, Spaces}

    Ritmica.Access.for_account(actor, org, :journal, fn context, member ->
      with {:ok, _} <-
             Access.branch(member, branch.id, prefix: OrganizationStorage.prefix(context)) do
        Repo.with_organization(context, fn ->
          {left, right} = Ritmica.Scheduling.Calendar.bounds(day, branch)
          spaces = Spaces.settings(org, branch.id, availability: true, include_archived: true)

          spans =
            if mode, do: Spaces.reservations(org, [branch.id], left, right), else: []

          {:ok, %{spaces: spaces, spans: spans, left: left, right: right}}
        end)
      end
    end)
  end

  alias Ritmica.Scheduling.SessionCommands

  defdelegate save_work_entry(context, customer, service, spec, payment),
    to: SessionCommands,
    as: :save_with_customer

  defdelegate save_group_schedule(context, service, attrs),
    to: SessionCommands,
    as: :save_schedule_with_customers

  defdelegate book_participant(actor, org, kind, key, request, input), to: SessionCommands
  defdelegate cancel_participant(actor, org, kind, id, rev, reason), to: SessionCommands
  defdelegate participant_attendance(actor, org, kind, id, rev, attendance), to: SessionCommands
  defdelegate preview_cancellation(actor, org, kind, id, reason), to: SessionCommands
  defdelegate confirm_cancellation(actor, org, kind, id, digest, proof), to: SessionCommands

  defdelegate confirm_move(actor, org, move), to: Ritmica.Scheduling.ConfirmMove, as: :confirm

  defdelegate close_attendance(actor, org, id), to: Ritmica.Scheduling.AttendanceSheet, as: :close

  defdelegate correct_attendance(actor, org, session, booking, revision, attendance, reason),
    to: Ritmica.Scheduling.AttendanceSheet,
    as: :correct

  defdelegate confirm_group_copy(actor, org, branch, rows, range, weekdays, revision, key),
    to: Ritmica.Scheduling.GroupScheduleCopy,
    as: :confirm

  defdelegate preview_group_copy(actor, org, branch, rows, range, weekdays),
    to: Ritmica.Scheduling.GroupScheduleCopy,
    as: :preview

  defdelegate change_session(actor, org, branch, id, start, capacity, expected, kind, edits),
    to: Ritmica.Scheduling.Groups,
    as: :change_session

  defdelegate change_session_spaces(actor, org, branch, series, kind, selections, key),
    to: Ritmica.Scheduling.Groups,
    as: :change_spaces

  defdelegate set_public_booking_mode(actor, org, branch, session, mode, kind),
    to: Ritmica.Scheduling.Groups,
    as: :set_public_booking_mode

  defdelegate create_group(actor, org, branch, service, attrs, key),
    to: Ritmica.Scheduling.Groups,
    as: :create

  defdelegate delete_group(actor, org, branch, series, revision, key, kind),
    to: Ritmica.Scheduling.Groups,
    as: :delete

  defdelegate add_group_dates(actor, org, series, specs, key),
    to: Ritmica.Scheduling.Groups,
    as: :add

  defdelegate replace_group_trainer(actor, org, series, selection, trainer),
    to: Ritmica.Scheduling.Groups,
    as: :replace

  defdelegate groups(actor, org, branch, day, space, request),
    to: Ritmica.Scheduling.Groups,
    as: :list

  defdelegate upcoming_groups(actor, org, branch, day, now),
    to: Ritmica.Scheduling.Groups,
    as: :upcoming

  defdelegate group_schedules(actor, org, branch, filters, kind, request),
    to: Ritmica.Scheduling.Groups,
    as: :schedules

  defdelegate schedule_trainers(actor, org, branch, kind),
    to: Ritmica.Scheduling.Groups,
    as: :schedule_trainers

  defdelegate group_series(actor, org, branch, id, kind),
    to: Ritmica.Scheduling.Groups,
    as: :series

  defdelegate session(actor, org, branch, id, kind), to: Ritmica.Scheduling.Groups, as: :session
  defdelegate session(actor, org, branch, id), to: Ritmica.Scheduling.Groups, as: :session

  defdelegate preview_session(actor, org, branch, id, capacity, start, finish, space, kind),
    to: Ritmica.Scheduling.Groups,
    as: :preview_session

  defdelegate preview_group_spaces(actor, org, branch, kind, service, specs, excluded),
    to: Ritmica.Scheduling.Groups,
    as: :preview_spaces

  defdelegate preview_existing_spaces(actor, org, branch, kind, sessions),
    to: Ritmica.Scheduling.Groups,
    as: :preview_existing_spaces

  defdelegate apply_windows(actor, org, branch, items, expected, key),
    to: Ritmica.Scheduling.Windows,
    as: :apply

  defdelegate remove_window(actor, org, branch, id, revision),
    to: Ritmica.Scheduling.Windows,
    as: :remove

  defdelegate windows(actor, org, branch, dates, ids, permission),
    to: Ritmica.Scheduling.Windows,
    as: :list

  defdelegate windows(actor, org, branch, dates, ids), to: Ritmica.Scheduling.Windows, as: :list

  defdelegate preview_windows(actor, org, branch, items),
    to: Ritmica.Scheduling.Windows,
    as: :preview

  defdelegate schedule_impact(actor, org, branch, person, days),
    to: Ritmica.Scheduling.Windows,
    as: :schedule_impact

  defdelegate following_windows(actor, org, branch, id),
    to: Ritmica.Scheduling.Windows,
    as: :following

  defdelegate window_forms(actor, org, branch), to: Ritmica.Scheduling.Windows, as: :public_forms

  defdelegate window_slots(actor, org, branch, service, people, dates, form),
    to: Ritmica.Scheduling.Windows,
    as: :slots

  defdelegate explain_window(actor, org, branch, person, service, start, form),
    to: Ritmica.Scheduling.Windows,
    as: :explain

  defdelegate window_offers(actor, org, branch, person),
    to: Ritmica.Scheduling.Windows,
    as: :offers

  defdelegate journal_services(actor, org, branch),
    to: Ritmica.Scheduling.Windows,
    as: :journal_services

  defdelegate branch_day(actor, org, branch, block, now),
    to: Ritmica.Scheduling.BranchDay,
    as: :read

  defdelegate work_schedule_facts(actor, org, branch, ids, days),
    to: Ritmica.Scheduling.WorkScheduleFacts,
    as: :list

  defdelegate journal(actor, org, branch, day, view, filters),
    to: Ritmica.Scheduling.Journal,
    as: :list

  defdelegate payment_filter_available?(actor, org),
    to: Ritmica.Scheduling.Journal,
    as: :payment_filter_available?

  defdelegate booking_due(actor, org, id), to: Ritmica.Scheduling.Journal, as: :booking_due

  defdelegate journal_performers(actor, org, branch, scope),
    to: Ritmica.Scheduling.Journal,
    as: :performers

  defdelegate journal_performers(actor, org, branch),
    to: Ritmica.Scheduling.Journal,
    as: :performers

  defdelegate free_windows(actor, org, branch, day, days, filters),
    to: Ritmica.Scheduling.Journal,
    as: :free_windows

  defdelegate journal_sessions(actor, org, branch, day, view, filters),
    to: Ritmica.Scheduling.Journal,
    as: :sessions

  defdelegate journal_sessions(actor, org, branch, day, view),
    to: Ritmica.Scheduling.Journal,
    as: :sessions

  defdelegate customer_visits(actor, org, customer, before_id),
    to: Ritmica.Scheduling.Journal,
    as: :customer_visits

  defdelegate booking_history(actor, org, booking, request),
    to: Ritmica.Scheduling.Journal,
    as: :booking_history

  defdelegate editor_history(actor, org, booking, request),
    to: Ritmica.Scheduling.Journal,
    as: :editor_history

  defdelegate online_hours(branch, performer, day), to: Ritmica.Scheduling.OnlineHours, as: :get
  defdelegate public_organization(slug), to: Ritmica.Scheduling.Scope
end
