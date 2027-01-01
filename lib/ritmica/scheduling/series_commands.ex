defmodule Ritmica.Scheduling.SeriesCommands do
  @moduledoc false
  import Ecto.Query
  import Ritmica.Scheduling.Workdays, only: [add_break: 8, list_branch_rules: 2]
  import Ecto.Changeset
  alias Ritmica.Access
  alias Ritmica.Audit
  alias Ritmica.Repo
  alias Ritmica.Scheduling.Calendar
  alias Ritmica.Scheduling.Occupancy
  alias Ritmica.Scheduling.Offers
  alias Ritmica.Scheduling.Projection
  alias Ritmica.Scheduling.SeriesPlan
  alias Ritmica.Scheduling.Rule
  alias Ritmica.Scheduling.Scope
  alias Ritmica.Scheduling.Series
  alias Ritmica.Scheduling.Session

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
           {:ok, sessions} <- insert_sessions(series, branch, specs, :shifts, :new),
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
               Ritmica.Catalog.booking_policy(branch, service_id),
               DateTime.utc_now()
             ) || {:error, :invalid_time},
           {:ok, series} <- save_series(branch, service_id, %{name: name, kind: :personal}),
           {:ok, [session]} <-
             insert_sessions(series, branch, [spec], :branch_hours, :new),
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
      Projection.batch(fn ->
        with :ok <- manage_series(member),
             {:ok, %{schedule_mode: :pro} = branch} <- Scope.branch(member, org, branch_id),
             {:ok, series} <-
               Access.found(
                 Repo.get_by(Series,
                   organization_id: org,
                   branch_id: branch_id,
                   id: id,
                   kind: kind
                 )
               ),
             series <- Repo.one!(from(s in Series, where: s.id == ^series.id, lock: "FOR UPDATE")),
             :ok <- authorize_group_change(member, operation, kind),
             sessions =
               Repo.all(
                 from(s in Session, where: s.series_id == ^id, order_by: s.id, lock: "FOR UPDATE")
               ),
             :ok <-
               Ritmica.Visits.Relations.dependencies(
                 :locked_sessions,
                 [{:series, series.id}],
                 :session,
                 fn _ -> Enum.map(sessions, & &1.id) end
               ),
             current_breaks = group_series_breaks(id),
             :ok <- lock_series_performers(org, sessions, current_breaks, operation),
             {:ok, selected, current_breaks} <-
               replacement_scope(
                 member,
                 branch,
                 series,
                 sessions,
                 current_breaks,
                 expected,
                 operation
               ),
             :ok <- preserve_booked_series(branch, sessions, selected, operation),
             :ok <- release_series_schedule(selected, current_breaks),
             operation =
               preserve_personal_series_mode(
                 series,
                 if(selected == [], do: sessions, else: selected),
                 operation
               ),
             {:ok, result} <- apply_group_series(actor, branch, series, operation),
             {:ok, _} <- Audit.record(actor, org, group_series_audit(operation), id) do
          {:ok, result}
        else
          {:ok, _branch} -> {:error, :forbidden}
          error -> error
        end
      end)
    end)
  end

  defp with_series_write(actor, org, :personal, fun),
    do: Access.run_locked(actor, org, :edit_schedule, "FOR SHARE", fun)

  defp with_series_write(actor, org, :group, fun),
    do: Access.run(actor, org, :edit_groups, fun)

  defp with_series_write(_, _, _, _), do: {:error, :forbidden}

  defp authorize_series_kind(%{schedule_mode: :pro}, service, kind) do
    type = if kind == :personal, do: "individual", else: "group"

    if Ritmica.Catalog.service_type?(service, type),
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
  defp group_series_audit({:edit, _, %{editable_ids: []}, _}), do: "class_series.sessions_added"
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

    payload |> Ritmica.Organizations.Directory.fingerprint() |> Base.encode16(case: :lower)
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
    branch = Ritmica.Organizations.Directory.branch!(series.branch_id)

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

  # A partial edit keeps the identity of every date with history, including
  # cancelled bookings. Recompute the exact selection under the session locks.
  def editable_session_ids(series, sessions, branch) do
    ids = Enum.map(sessions, & &1.id)
    now = DateTime.utc_now()

    protected =
      from(b in Ritmica.Scheduling.Booking, where: b.session_id in ^ids, select: b.session_id)
      |> union(^from(n in Ritmica.Notes.Note, where: n.session_id in ^ids, select: n.session_id))
      |> union(
        ^from(c in Ritmica.Payments.ShiftCancellation,
          where: c.session_id in ^ids,
          select: c.session_id
        )
      )
      |> union(
        ^from(i in Ritmica.Payments.ShiftItem, where: i.session_id in ^ids, select: i.session_id)
      )
      |> Repo.all()
      |> MapSet.new()

    eligible =
      Enum.filter(sessions, fn session ->
        is_nil(session.cancelled_at) and is_nil(session.attendance_closed_at) and
          DateTime.after?(session.starts_at, now) and not MapSet.member?(protected, session.id) and
          (series.kind == :personal or session.public_booking_mode == :online)
      end)

    if series_booking_mode_protected?(series, eligible),
      do: [],
      else: regular_ids(eligible, branch)
  end

  # Older series and individually edited dates may have different settings.
  # Use the most frequent local interval, breaking ties by creation order.
  def regular_ids(sessions, branch) do
    local = fn time -> time |> DateTime.shift_zone!(branch.time_zone) |> DateTime.to_time() end

    sessions
    |> Enum.group_by(
      fn s ->
        {s.performer_id, s.space_id, s.capacity, local.(s.starts_at), local.(s.ends_at),
         s.public_booking_mode}
      end,
      & &1.id
    )
    |> Map.values()
    |> Enum.max_by(&{length(&1), -Enum.min(&1)}, fn -> [] end)
    |> Enum.sort()
  end

  defp replacement_scope(member, branch, series, sessions, breaks, expected, operation) do
    if group_series_revision(series, sessions, breaks) != expected do
      {:error, :stale_selection}
    else
      select_replacement(member, branch, series, sessions, breaks, operation)
    end
  end

  defp select_replacement(
         _,
         branch,
         series,
         sessions,
         _,
         {:edit, service, %{editable_ids: ids} = attrs, _}
       ) do
    cond do
      service != series.service_id or Map.get(attrs, :breaks, []) != [] ->
        {:error, :series_protected}

      ids == [] and series_booking_mode_protected?(series, sessions) ->
        {:error, :series_public_booking_protected}

      # An empty selection appends dates without releasing any existing slots.
      ids == [] ->
        {:ok, [], []}

      ids != editable_session_ids(series, sessions, branch) ->
        {:error, :stale_selection}

      true ->
        selected = MapSet.new(ids)
        {:ok, Enum.filter(sessions, &MapSet.member?(selected, &1.id)), []}
    end
  end

  defp select_replacement(member, _branch, series, sessions, breaks, _) do
    cond do
      reason = group_series_protection(series, sessions, breaks) ->
        {:error, reason}

      breaks != [] && !Ritmica.Permissions.available?(member, :edit_schedule) ->
        {:error, :forbidden}

      true ->
        {:ok, sessions, breaks}
    end
  end

  # With clients, removing a date requires the individual cancellation workflow.
  defp preserve_booked_series(
         branch,
         sessions,
         selected,
         {:edit, _, %{editable_ids: _, sessions: specs}, _}
       ) do
    ids = Enum.map(sessions, & &1.id)
    by_day = fn rows -> Enum.frequencies_by(rows, &Calendar.local_date(&1.starts_at, branch)) end
    counts = by_day.(specs)

    reduced? =
      Enum.any?(by_day.(selected), fn {day, count} -> Map.get(counts, day, 0) < count end)

    if reduced? and
         Repo.exists?(
           from(b in Ritmica.Scheduling.Booking,
             where: b.session_id in ^ids and b.status in [:confirmed, :completed]
           )
         ),
       do: {:error, :booked_series_reduction},
       else: :ok
  end

  defp preserve_booked_series(_, _, _, _), do: :ok

  defp release_series_schedule([], []), do: :ok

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

  defp apply_group_series(
         _,
         branch,
         series,
         {:edit, service, %{editable_ids: _, sessions: specs}, _}
       ) do
    with :ok <- authorize_series_kind(branch, service, series.kind),
         {:ok, sessions} <- insert_sessions(series, branch, specs) do
      {:ok, %{series: series, sessions: sessions}}
    end
  end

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

  defp series_allowed?(%Access{} = member, series) do
    ids = from(p in Scope.performers(member), select: p.id)

    not Ritmica.Permissions.own_only?(member) or
      Repo.exists?(
        from(s in Session, where: s.series_id == ^series.id and s.performer_id in subquery(ids))
      )
  end

  defp manage_series(%Access{role: role}) when role in [:owner, :admin], do: :ok
  defp manage_series(_), do: {:error, :forbidden}

  defp weekly_specs(
         branch,
         %{
           weekly: %{first_day: day, time: time, count: count} = weekly,
           performer_id: performer
         } = attrs
       ) do
    with {:ok, starts} <-
           SeriesPlan.weekly(branch, day, time, count, Map.get(weekly, :every_weeks, 1)) do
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

  defp insert_sessions(series, branch, specs, policy \\ :shifts, origin \\ :existing)

  defp insert_sessions(series, branch, specs, policy, origin)
       when is_list(specs) and length(specs) in 1..104 do
    specs =
      if Enum.any?(specs, &(is_map(&1) and not Map.has_key?(&1, :capacity))) do
        service = Ritmica.Catalog.session_defaults!(series.service_id)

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
          origin == :existing and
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

          # Consecutive dates share a query even across week boundaries. Keep
          # sparse recurrences separate and bound each read to four weeks.
          free =
            days
            |> Enum.with_index()
            |> Enum.chunk_by(fn {day, index} -> Date.to_gregorian_days(day) - index end)
            |> Enum.flat_map(&Enum.chunk_every(&1, 28))
            |> Enum.reduce(%{}, fn chunk, acc ->
              {first, _} = hd(chunk)
              {last, _} = List.last(chunk)
              Map.merge(acc, Calendar.free_windows(branch, ids, Date.range(first, last)))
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

  defp insert_sessions(_, _, _, _, _), do: {:error, :invalid_sessions}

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

  def group_fits?(branch, service, spec, {left, right} = span, windows, intervals, rules) do
    Ritmica.Scheduling.Window.permits?(windows, service, spec.starts_at, span) and
      (Calendar.fits?(branch, span, intervals) or
         (spec[:open_group_time] == true and
            group_extension?(branch, spec, left, right, windows, rules)))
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
            extend_session?(branch, spec, span, windows)))
  end

  defp extend_session?(branch, spec, {left, right}, windows) do
    {:ok, rules} = list_branch_rules(branch, spec.performer_id)
    group_extension?(branch, spec, left, right, windows, rules)
  end

  defp group_extension?(branch, spec, left, right, windows, rules) do
    addition = %{starts_at: left, ends_at: right, kind: :open}

    Calendar.fits?(branch, {left, right}, fn day ->
      if spec[:override_day_off] == true or Calendar.workday_available?(rules, day),
        do: Calendar.working(branch, day, rules, [addition | windows]),
        else: []
    end)
  end

  defp insert_group_batch(series, branch, entries, offers, windows, free, policy) do
    ids =
      for {spec, _} <- entries,
          policy == :branch_hours or spec[:open_group_time] == true,
          do: spec.performer_id

    rules = Ritmica.Scheduling.Workdays.rules_by_performer(branch, Enum.uniq(ids))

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
            Map.get(rules, spec.performer_id, []),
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
                 Ritmica.Spaces.check(series.organization_id, rows, lock: true) do
            {_, sessions} = Repo.insert_all(Session, rows, returning: true)
            by_id = Map.new(sessions, &{&1.occupancy_id, &1})
            :ok = Projection.invalidate_spans(reserved)

            {:ok,
             Enum.map(rows, &Map.fetch!(by_id, &1.occupancy_id))
             |> Ritmica.Spaces.decorate()}
          end

        conflicts ->
          {:error, {:unavailable, conflicts}}
      end
    end
  end

  defp session_fits?(:branch_hours, branch, service, spec, span, windows, rules, _free) do
    Ritmica.Scheduling.Window.permits?(windows, service, spec.starts_at, span) and
      Calendar.manual_session_fits?(branch, span, rules)
  end

  defp session_fits?(:shifts, branch, service, spec, span, windows, rules, free),
    do:
      group_fits?(
        branch,
        service,
        spec,
        span,
        windows,
        &Map.get(free, {spec.performer_id, &1}, []),
        rules
      )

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
        if Enum.any?(sessions, &Ritmica.ShiftCancellations.Closing.session_closing?(&1.id)),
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
end
