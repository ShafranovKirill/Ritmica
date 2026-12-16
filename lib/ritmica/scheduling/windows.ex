defmodule Ritmica.Scheduling.Windows do
  @moduledoc "Preview and commit bounded batches of manual availability changes."
  import Ecto.Query
  alias Ritmica.{Access, Audit, Permissions, Repo}
  alias Ritmica.Spaces.Availability

  alias Ritmica.Scheduling.{
    Calendar,
    Command,
    Occupancy,
    Offers,
    Projection,
    Rule,
    Scope,
    Series,
    Session,
    Window
  }

  def can_edit?(member),
    do:
      Permissions.available?(
        member,
        if(Permissions.own_only?(member), do: :edit_own_windows, else: :edit_schedule)
      )

  def calculated?(%{managed_schedule: true, mode: :pro}), do: true
  def calculated?(_), do: false

  def can_open?(member), do: can_edit?(member) and not calculated?(member)

  def journal_services(actor, org, branch_id) do
    Access.run(actor, org, :journal, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id) do
        offers = Offers.for_service(branch, nil, :any, member)

        services =
          for o <- Enum.uniq_by(offers, & &1.service_id),
              do: %{id: o.service_id, name: o.service_name, service_type: o.service_type}

        {:ok, Enum.sort_by(services, & &1.name)}
      end
    end)
  end

  def can_place_groups?(member),
    do:
      member.role in [:owner, :admin] and not Permissions.own_only?(member) and
        Permissions.available?(member, :edit_groups)

  def preview(actor, org, branch, items),
    do:
      scoped(actor, org, branch, items, fn b, rows ->
        {:ok, inspect_items(b, rows)}
      end)

  def apply(actor, org, branch, items, expected, key) do
    scoped(actor, org, branch, items, fn b, rows ->
      Command.run(
        org,
        "journal_windows",
        key,
        {actor, branch, rows, expected},
        fn ->
          fresh = inspect_items(b, rows, lock: true)

          if fresh == expected and Enum.all?(fresh, &is_nil(&1.conflict)) do
            save(actor, b, fresh)
          else
            {:error, {:review, fresh}}
          end
        end,
        &{:ok, &1}
      )
    end)
  end

  defp scoped(actor, org, branch, items, callback)
       when is_list(items) and length(items) in 1..104 do
    Access.run(actor, org, :journal, fn member ->
      rows = Enum.uniq(items)

      with true <-
             can_edit?(member) or
               (can_place_groups?(member) and Enum.all?(rows, &match?(%{kind: :group}, &1))),
           {:ok, b} <- Scope.branch(member, org, branch),
           true <- Window.installed?(b) and Enum.all?(rows, &valid?/1),
           :ok <- allow_mode(b, rows),
           true <-
             Enum.all?(rows, &(&1.kind != :group)) or
               (can_place_groups?(member) and
                  Ritmica.Blocks.enabled?(org, :group_classes)),
           ids = Enum.uniq(Enum.map(rows, & &1.performer_id)),
           locked = Scope.lock_performers(org, ids, :write),
           true <-
             length(locked) == length(ids) and
               Enum.all?(locked, &(is_nil(&1.dismissed_at) and !&1.archived)) and
               Enum.all?(ids, &(Scope.performer_allowed?(member, &1) and Scope.assigned?(b, &1))) do
        rows =
          Enum.map(rows, fn row ->
            if row.kind == :group,
              do: Map.put(row, :open_group_time, Permissions.available?(member, :edit_schedule)),
              else: row
          end)

        callback.(b, rows)
      else
        false -> {:error, :invalid_selection}
        error -> error
      end
    end)
  end

  defp scoped(_, _, _, _, _), do: {:error, :invalid_selection}

  defp allow_mode(%{schedule_mode: :pro}, rows) do
    if Enum.any?(rows, &(&1.kind in [:open, :exact])), do: {:error, :mode_restricted}, else: :ok
  end

  defp allow_mode(_, _), do: :ok

  defp valid?(
         %{
           performer_id: id,
           kind: kind,
           starts_at: %DateTime{} = left,
           ends_at: %DateTime{} = right,
           service_ids: services
         } = item
       ) do
    (is_nil(item[:source_id]) or
       (is_integer(item[:source_id]) and is_integer(item[:source_revision]))) and
      (kind != :group or is_nil(item[:capacity]) or item[:capacity] in 1..2_147_483_647) and
      valid_group_options?(item) and
      is_integer(id) and kind in [:open, :exact, :closed, :group] and
      DateTime.before?(left, right) and
      (is_nil(services) or
         (is_list(services) and services != [] and Enum.all?(services, &is_integer/1))) and
      (kind not in [:exact, :group] or
         (is_struct(item[:session_start], DateTime) and length(services || []) == 1))
  end

  defp valid?(_), do: false

  defp valid_group_options?(%{kind: :group} = item) do
    valid_end? =
      case {item[:session_start], item[:session_end]} do
        {_, nil} -> true
        {%DateTime{} = from, %DateTime{} = to} -> DateTime.diff(to, from, :second) in 60..86_400
        _ -> false
      end

    valid_end? and (is_nil(item[:space_id]) or is_integer(item[:space_id]))
  end

  defp valid_group_options?(_), do: true

  defp inspect_items(branch, rows, opts \\ []) do
    ids = Enum.uniq(Enum.map(rows, & &1.performer_id))
    left = rows |> Enum.map(& &1.starts_at) |> Enum.min(DateTime)
    right = rows |> Enum.map(& &1.ends_at) |> Enum.max(DateTime)
    old = Window.overlapping(branch, ids, {left, right})
    source_ids = Enum.flat_map(rows, &List.wrap(&1[:source_id]))

    sources =
      Repo.all(
        from(w in Window,
          where:
            w.organization_id == ^branch.organization_id and w.branch_id == ^branch.id and
              w.id in ^source_ids and w.performer_id in ^ids
        )
      )
      |> Map.new(&{&1.id, &1})

    {occupied_left, occupied_right} =
      Enum.reduce(Map.values(sources), {left, right}, fn source, {l, r} ->
        {Enum.min([l, source.starts_at], DateTime), Enum.max([r, source.ends_at], DateTime)}
      end)

    occupied =
      Repo.all(
        from(o in Occupancy,
          where:
            o.organization_id == ^branch.organization_id and o.performer_id in ^ids and o.active and
              o.starts_at < ^occupied_right and o.ends_at > ^occupied_left
        )
      )

    rules = Repo.all(from(r in Rule, where: r.branch_id == ^branch.id and r.performer_id in ^ids))
    offers = Offers.for_service(branch, nil, :any, :system)
    series_conflicts = series_conflicts(branch, rows)

    public_pairs =
      if Enum.any?(rows, &(&1.kind == :exact)) and
           Scope.allow_public(branch.organization_id) == :ok do
        MapSet.new(
          Offers.for_service(branch, nil, :any, :public),
          &{&1.performer_id, &1.service_id}
        )
      else
        MapSet.new()
      end

    capacities =
      rows
      |> Enum.flat_map(fn row -> if row.kind == :group, do: row.service_ids, else: [] end)
      |> Enum.uniq()
      |> group_capacities(branch.organization_id)

    Enum.map(rows, fn row ->
      own = Enum.filter(rules, &(&1.performer_id == row.performer_id))

      days =
        Date.range(
          Calendar.local_date(row.starts_at, branch),
          Calendar.local_date(DateTime.add(row.ends_at, -1, :microsecond), branch)
        )

      collision = fn other ->
        other.performer_id == row.performer_id and DateTime.before?(other.starts_at, row.ends_at) and
          DateTime.after?(other.ends_at, row.starts_at)
      end

      source = sources[row[:source_id]]
      existing = Enum.filter(old, &(collision.(&1) and &1.id != row[:source_id]))
      span = {row.starts_at, row.ends_at}

      same =
        Enum.find(existing, fn w ->
          w.kind == row.kind && w.service_ids == row.service_ids &&
            DateTime.compare(w.starts_at, row.starts_at) == :eq &&
            DateTime.compare(w.ends_at, row.ends_at) == :eq &&
            same_start?(w.session_start, row[:session_start])
        end)

      available =
        Enum.filter(
          offers,
          &(&1.performer_id == row.performer_id and
              &1.service_type == "group" == (row.kind == :group))
        )

      no_change =
        is_nil(source) and row.kind == :open and is_nil(row.service_ids) and
          Calendar.fits?(
            branch,
            span,
            &Calendar.working(
              branch,
              &1,
              own,
              old |> Enum.filter(fn w -> w.performer_id == row.performer_id end)
            )
          )

      compatible = fn other ->
        branch.schedule_mode == :master and row.kind == :open and other.kind == :open and
          row[:replace] != true
      end

      conflict =
        cond do
          row[:source_id] &&
              (is_nil(source) or source.revision != row[:source_revision] or
                 source.performer_id != row.performer_id or row.kind == :group or
                 not DateTime.after?(source.starts_at, DateTime.utc_now())) ->
            :stale

          source && Enum.count(rows, &(&1[:source_id] == source.id)) > 1 ->
            :overlap

          not DateTime.after?(row.ends_at, DateTime.utc_now()) ->
            :stale

          source &&
              Enum.any?(
                occupied,
                &(&1.performer_id == source.performer_id and
                    DateTime.before?(&1.starts_at, source.ends_at) and
                      DateTime.after?(&1.ends_at, source.starts_at))
              ) ->
            :occupied

          Enum.any?(occupied, collision) ->
            :occupied

          Enum.any?(rows, &(&1 != row and collision.(&1) and not compatible.(&1))) ->
            :overlap

          Enum.any?(existing, &(not compatible.(&1))) and is_nil(same) and
              (row[:replace] != true or row.kind == :group or
                 Enum.any?(existing, fn w ->
                   w.id in source_ids or
                       (w.kind == :exact and
                          (DateTime.after?(row.starts_at, w.starts_at) or
                             DateTime.before?(row.ends_at, w.ends_at)))
                 end)) ->
            :overlap

          row.kind == :group and is_integer(row[:group_series]) and
              MapSet.member?(
                series_conflicts,
                series_start_key(row.group_series, row.session_start)
              ) ->
            :series_start

          not Enum.all?(row.service_ids || [], fn id ->
            Enum.any?(available, &(&1.service_id == id))
          end) ->
            :offer

          row.kind in [:exact, :group] and not exact_bounds?(row, available) ->
            :offer

          row.kind == :group and row[:open_group_time] != true and
              not Calendar.fits?(
                branch,
                span,
                &Calendar.working(
                  branch,
                  &1,
                  own,
                  Enum.filter(old, fn w -> w.performer_id == row.performer_id end)
                )
              ) ->
            :outside_shift

          row.kind != :closed and row[:override_day_off] != true and
              Enum.any?(days, &(not Calendar.workday_available?(own, &1))) ->
            :day_off

          row.kind != :closed and
              not Calendar.fits?(branch, span, &Calendar.working(branch, &1, own, [row])) ->
            :break

          true ->
            nil
        end

      affected_ids = occupied |> Enum.filter(collision) |> Enum.map(& &1.id)

      affected_bookings =
        if affected_ids == [] do
          []
        else
          Repo.all(
            from(b in Ritmica.Scheduling.Booking,
              left_join: s in Ritmica.Scheduling.Session,
              on: s.id == b.session_id,
              where:
                b.branch_id == ^branch.id and b.status == :confirmed and
                  (b.occupancy_id in ^affected_ids or s.occupancy_id in ^affected_ids),
              order_by: b.id,
              select: b.id
            )
          )
        end

      cabinet_only =
        row.kind == :exact and
          (not MapSet.member?(public_pairs, {row.performer_id, hd(row.service_ids)}) or
             not Window.allowed_start?(
               branch,
               row.performer_id,
               hd(row.service_ids),
               row.session_start,
               DateTime.utc_now(),
               [row],
               false
             ))

      %{
        item: row,
        reservation: group_reservation(branch, row, conflict, available, capacities),
        group_space: nil,
        affected_bookings: affected_bookings,
        source: source,
        conflict: conflict,
        existing: same && same.id,
        unchanged: no_change and existing == [],
        replace: if(is_nil(same) and row[:replace] == true, do: existing, else: []),
        minimum_minutes:
          if(row.kind == :open && row.service_ids != nil,
            do:
              available
              |> Enum.filter(&(&1.service_id in row.service_ids))
              |> Enum.map(
                &(&1.duration_minutes + &1.buffer_before_minutes + &1.buffer_after_minutes)
              )
              |> Enum.min(fn -> nil end)
          ),
        cabinet_only: cabinet_only
      }
    end)
    |> inspect_spaces(branch.organization_id, opts)
  end

  defp series_conflicts(branch, rows) do
    requested = Enum.filter(rows, &(&1.kind == :group and is_integer(&1[:group_series])))

    if requested == [] do
      MapSet.new()
    else
      series_ids = Enum.map(requested, & &1.group_series) |> Enum.uniq()
      starts = Enum.map(requested, &Calendar.utc(&1.session_start)) |> Enum.uniq()

      existing =
        Repo.all(
          from(s in Session,
            where:
              s.organization_id == ^branch.organization_id and s.branch_id == ^branch.id and
                s.series_id in ^series_ids and s.starts_at in ^starts,
            select: {s.series_id, s.starts_at}
          )
        )

      repeated =
        requested
        |> Enum.frequencies_by(&series_start_key(&1.group_series, &1.session_start))
        |> Enum.filter(fn {_, count} -> count > 1 end)
        |> Enum.map(&elem(&1, 0))

      MapSet.union(
        MapSet.new(existing, fn {series, start} -> series_start_key(series, start) end),
        MapSet.new(repeated)
      )
    end
  end

  defp series_start_key(series, start), do: {series, DateTime.to_unix(start, :microsecond)}

  defp group_capacities([], _org), do: %{}

  defp group_capacities(ids, org) do
    Repo.all(
      from(s in Ritmica.Catalog.Service,
        where: s.organization_id == ^org and s.id in ^ids,
        select: {s.id, s.capacity}
      )
    )
    |> Map.new()
  end

  defp group_reservation(branch, %{kind: :group} = row, nil, offers, capacities) do
    service_id = hd(row.service_ids)
    offer = Enum.find(offers, &(&1.service_id == service_id))

    %{
      branch_id: branch.id,
      performer_id: row.performer_id,
      service_id: service_id,
      starts_at: row.session_start,
      ends_at:
        row[:session_end] || DateTime.add(row.session_start, offer.duration_minutes, :minute),
      space_id: row[:space_id],
      capacity: row[:capacity] || Map.fetch!(capacities, service_id),
      buffer_before_minutes: offer.buffer_before_minutes,
      buffer_after_minutes: offer.buffer_after_minutes
    }
  end

  defp group_reservation(_, _, _, _, _), do: nil

  defp inspect_spaces(checked, org, opts) do
    rows = Enum.flat_map(checked, &List.wrap(&1.reservation))
    assigned = Availability.report(org, rows, opts)

    {reviewed, []} =
      Enum.map_reduce(checked, assigned, fn
        %{reservation: nil} = row, rest ->
          {row, rest}

        row, [%{error: nil, space_id: id} | rest] ->
          {%{row | group_space: id}, rest}

        row, [%{error: error} | rest] ->
          {%{row | conflict: {:space, error}}, rest}
      end)

    reviewed
  end

  defp same_start?(nil, nil), do: true

  defp same_start?(%DateTime{} = left, %DateTime{} = right),
    do: DateTime.compare(left, right) == :eq

  defp same_start?(_, _), do: false

  defp exact_bounds?(row, available) do
    case Enum.find(available, &(&1.service_id in row.service_ids)) do
      nil ->
        false

      offer ->
        {left, right} =
          Calendar.occupied_span(
            row.session_start,
            (row.kind == :group && row[:session_end]) ||
              DateTime.add(row.session_start, offer.duration_minutes, :minute),
            offer
          )

        DateTime.compare(left, row.starts_at) == :eq and
          DateTime.compare(right, row.ends_at) == :eq
    end
  end

  defp save(actor, branch, checked) do
    {groups, manual} = Enum.split_with(checked, &(&1.item.kind == :group))

    with {:ok, sessions} <- save_groups(actor, branch, groups),
         {:ok, rules} <- save_manual(actor, branch, manual) do
      {:ok, sessions ++ rules}
    end
  end

  defp save_groups(actor, branch, checked) do
    checked
    |> Enum.group_by(fn %{item: item} ->
      bucket =
        if item[:group_series], do: {:series, item.group_series}, else: {:new, item.performer_id}

      {hd(item.service_ids), bucket}
    end)
    |> Enum.reduce_while({:ok, []}, fn {{service_id, bucket}, entries}, {:ok, ids} ->
      service = Repo.get!(Ritmica.Catalog.Service, service_id)

      specs =
        Enum.map(entries, fn %{item: item, group_space: space_id} ->
          %{
            starts_at: item.session_start,
            ends_at: item[:session_end],
            space_id: space_id,
            performer_id: item.performer_id,
            capacity: item[:capacity] || service.capacity,
            open_group_time: item.open_group_time,
            override_day_off: item[:override_day_off] == true
          }
        end)

      result =
        case bucket do
          {:series, series_id} ->
            with %{} <-
                   Repo.get_by(Series,
                     id: series_id,
                     organization_id: branch.organization_id,
                     branch_id: branch.id,
                     service_id: service_id
                   ),
                 do:
                   Ritmica.Scheduling.add_sessions(
                     actor,
                     branch.organization_id,
                     series_id,
                     specs
                   )

          {:new, _} ->
            with {:ok, %{sessions: sessions}} <-
                   Ritmica.Scheduling.create_series(
                     actor,
                     branch.organization_id,
                     branch.id,
                     service_id,
                     %{name: service.name, sessions: specs}
                   ),
                 do: {:ok, sessions}
        end

      case result do
        nil -> {:halt, {:error, :not_found}}
        {:ok, sessions} -> {:cont, {:ok, ids ++ Enum.map(sessions, & &1.id)}}
        error -> {:halt, error}
      end
    end)
  end

  defp save_manual(actor, branch, checked) do
    replaced = replace_intersections(checked)
    series = Ecto.UUID.generate()

    rows =
      for %{item: item, source: source, existing: nil, unchanged: false} <- checked do
        fields =
          Map.take(item, [
            :performer_id,
            :starts_at,
            :ends_at,
            :kind,
            :service_ids,
            :session_start
          ])

        if source do
          series_key = if item[:split_series], do: series, else: source.series_key

          source
          |> Ecto.Changeset.change(
            Map.merge(fields, %{series_key: series_key, revision: source.revision + 1})
          )
          |> Repo.update!()
        else
          struct!(
            Window,
            Map.merge(fields, %{
              organization_id: branch.organization_id,
              branch_id: branch.id,
              series_key: series
            })
          )
          |> Repo.insert!()
        end
      end

    with :ok <-
           Projection.invalidate_spans(
             rows ++ replaced ++ Enum.flat_map(checked, &List.wrap(&1.source))
           ),
         :ok <- audit(actor, branch, replaced, "journal_window.replaced"),
         :ok <- audit(actor, branch, rows, "journal_window.saved") do
      {:ok, Enum.map(rows, & &1.id) ++ for(%{existing: id} <- checked, is_integer(id), do: id)}
    end
  end

  defp replace_intersections(checked) do
    changes = for entry <- checked, old <- entry.replace, do: {old, entry.item}

    for {old, items} <- Enum.group_by(changes, &elem(&1, 0), &elem(&1, 1)) do
      fragments =
        Enum.reduce(items, [{old.starts_at, old.ends_at}], fn item, spans ->
          Enum.flat_map(spans, fn {left, right} ->
            for {l, r} <- [
                  {left, Enum.min([right, item.starts_at], DateTime)},
                  {Enum.max([left, item.ends_at], DateTime), right}
                ],
                DateTime.before?(l, r),
                do: {l, r}
          end)
        end)

      case fragments do
        [] ->
          Repo.delete!(old)

        [{left, right} | rest] ->
          old
          |> Ecto.Changeset.change(starts_at: left, ends_at: right, revision: old.revision + 1)
          |> Repo.update!()

          for {l, r} <- rest do
            attrs =
              Map.take(old, [
                :organization_id,
                :branch_id,
                :performer_id,
                :kind,
                :service_ids,
                :series_key
              ])

            struct!(Window, Map.merge(attrs, %{starts_at: l, ends_at: r})) |> Repo.insert!()
          end
      end

      old
    end
  end

  defp audit(actor, branch, rows, action) do
    Enum.reduce_while(rows, :ok, fn row, :ok ->
      case Audit.record(
             actor,
             branch.organization_id,
             action,
             row.id,
             branch.id,
             "journal_window"
           ) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  def list(actor, org, branch_id, dates, ids, permission \\ :journal)
      when permission in [:schedule, :journal] do
    Access.run(actor, org, permission, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id) do
        allowed = Enum.filter(ids, &Scope.performer_allowed?(member, &1))
        {left, _} = Calendar.bounds(dates.first, branch)
        {_, right} = Calendar.bounds(dates.last, branch)
        {:ok, Window.overlapping(branch, allowed, {left, right})}
      end
    end)
  end

  def schedule_impact(actor, org, branch_id, person, days) do
    Access.run(actor, org, :schedule, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id),
           true <- Scope.performer_allowed?(member, person) do
        dates =
          Enum.reduce(days, dynamic(false), fn day, query ->
            {l, r} = Calendar.bounds(day, branch)
            dynamic([x], ^query or (x.starts_at < ^r and x.ends_at > ^l))
          end)

        query = fn table ->
          from(x in table,
            where:
              x.organization_id == ^org and x.branch_id == ^branch_id and
                x.performer_id == ^person,
            where: ^dates,
            order_by: x.starts_at
          )
        end

        windows = if Window.installed?(branch), do: Repo.all(query.(Window)), else: []

        occupied =
          Repo.all(
            from(o in query.(Occupancy),
              where: o.active,
              select: %{starts_at: o.starts_at, ends_at: o.ends_at}
            )
          )

        {:ok, {windows, occupied}}
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  def following(actor, org, branch_id, id) do
    Access.run(actor, org, :journal, fn member ->
      with true <- can_edit?(member),
           {:ok, _} <- Scope.branch(member, org, branch_id),
           %Window{} = row <-
             Repo.get_by(Window, id: id, organization_id: org, branch_id: branch_id),
           true <- Scope.performer_allowed?(member, row.performer_id) do
        now = DateTime.utc_now()

        result =
          Repo.all(
            from(w in Window,
              where:
                w.branch_id == ^branch_id and w.organization_id == ^org and
                  w.series_key == ^row.series_key and w.starts_at >= ^row.starts_at and
                  w.starts_at > ^now,
              order_by: [w.starts_at, w.id],
              limit: 105
            )
          )

        if length(result) in 1..104 and
             Enum.all?(result, &Scope.performer_allowed?(member, &1.performer_id)),
           do: {:ok, result},
           else: {:error, :invalid_selection}
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  def public_forms(actor, org, branch_id) do
    Access.run(actor, org, :journal, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id) do
        forms =
          if (branch.schedule_mode == :pro or can_edit?(member)) and
               Scope.allow_public(org) == :ok do
            Repo.all(
              from(p in Ritmica.Publication.Page,
                join: v in Ritmica.Publication.Version,
                on: p.version_id == v.id and p.id == v.form_id,
                where: p.organization_id == ^org and is_nil(p.archived_at),
                order_by: p.id,
                select: {p.name, p.id, v.content}
              )
            )
            |> Enum.filter(fn {_, _, content} ->
              Ritmica.Publication.PublishedForm.branch?(content, branch_id)
            end)
            |> Enum.map(fn {name, id, _} -> {name, id} end)
          else
            []
          end

        {:ok, forms}
      end
    end)
  end

  def slots(actor, org, branch_id, service, people, dates, form) do
    Access.run(actor, org, :journal, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id) do
        offers =
          Offers.for_service(branch, service, :any, member)
          |> Enum.filter(&(&1.performer_id in people and &1.service_type != "group"))

        offers =
          cond do
            is_nil(form) ->
              offers

            branch.schedule_mode == :pro or can_edit?(member) ->
              published_offers(org, branch_id, form, offers)

            true ->
              []
          end

        {:ok,
         Ritmica.Scheduling.BookingWeek.journal_slots(branch, offers, dates, not is_nil(form))}
      end
    end)
  end

  defp published_offers(org, branch, form, offers) do
    alias Ritmica.Publication.PublishedForm

    with :ok <- Scope.allow_public(org),
         {:ok, _, version} <- PublishedForm.active(org, {:branch, {:id, form}, branch}),
         true <- Ritmica.Publication.ConditionalPaths.individual?(version.content),
         {:ok, catalog} <-
           PublishedForm.catalog(
             Repo.get!(Ritmica.Organizations.Organization, org),
             version.content
           ) do
      pairs =
        for o <- catalog.offerings,
            o.branch.id == branch and
              Ritmica.Publication.IndividualScenario.allows?(version.content, o),
            into: MapSet.new(),
            do: {o.service.id, o.performer.id}

      Enum.filter(offers, &MapSet.member?(pairs, {&1.service_id, &1.performer_id}))
    else
      _ -> []
    end
  end

  def explain(actor, org, branch_id, person, service, start, form) do
    Access.run(actor, org, :journal, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id),
           true <- Scope.performer_allowed?(member, person),
           [offer] <- Offers.for_service(branch, service, person, member) do
        branch = Ritmica.Catalog.Service.apply_policy(branch, service)

        span =
          Calendar.occupied_span(
            start,
            DateTime.add(start, offer.duration_minutes, :minute),
            offer
          )

        {left, right} = span

        intervals =
          Date.range(Calendar.local_date(left, branch), Calendar.local_date(right, branch))
          |> Enum.flat_map(&Calendar.free(branch, person, &1))
          |> Enum.map(fn {l, r} ->
            {DateTime.from_unix!(l, :microsecond), DateTime.from_unix!(r, :microsecond)}
          end)

        finish =
          Enum.reduce(intervals, left, fn {l, r}, acc ->
            if not DateTime.after?(l, acc) and DateTime.after?(r, acc), do: r, else: acc
          end)

        result =
          cond do
            form &&
                ((branch.schedule_mode != :pro and not can_edit?(member)) or
                   published_offers(org, branch_id, form, [offer]) == []) ->
              :unpublished

            not Window.permits?(
              branch,
              Window.overlapping(branch, [person], span),
              service,
              start,
              span
            ) ->
              :restricted

            not DateTime.after?(finish, left) ->
              :busy

            DateTime.before?(finish, right) ->
              {:short, div(DateTime.diff(right, finish, :second) + 59, 60)}

            not Window.allowed_start?(
              branch,
              person,
              service,
              start,
              DateTime.utc_now(),
              Window.overlapping(branch, [person], span),
              is_nil(form)
            ) ->
              :outside_online

            not Calendar.in_booking_window?(start, branch, DateTime.utc_now()) ->
              :outside_horizon

            true ->
              :available
          end

        {:ok, result}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  def offers(actor, org, branch_id, person) do
    Access.run(actor, org, :journal, fn member ->
      with {:ok, branch} <- Scope.branch(member, org, branch_id),
           true <- Scope.performer_allowed?(member, person) do
        {:ok, Offers.for_service(branch, nil, person, member)}
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  def remove(actor, org, branch_id, id, revision) do
    Access.run(actor, org, :journal, fn member ->
      with true <- can_edit?(member),
           {:ok, branch} <- Scope.branch(member, org, branch_id),
           %Window{} = row <-
             Repo.get_by(Window, id: id, organization_id: org, branch_id: branch_id),
           true <- Scope.performer_allowed?(member, row.performer_id),
           [_] <- Scope.lock_performers(org, [row.performer_id], :write),
           true <- DateTime.after?(row.starts_at, DateTime.utc_now()),
           false <-
             Repo.exists?(
               from(o in Occupancy,
                 where:
                   o.organization_id == ^org and o.performer_id == ^row.performer_id and
                     o.active and o.starts_at < ^row.ends_at and o.ends_at > ^row.starts_at
               )
             ),
           {1, _} <-
             Repo.delete_all(from(w in Window, where: w.id == ^id and w.revision == ^revision)),
           :ok <- Projection.invalidate_spans([row]),
           :ok <- audit(actor, branch, [row], "journal_window.removed") do
        {:ok, id}
      else
        _ -> {:error, :stale_selection}
      end
    end)
  end
end
