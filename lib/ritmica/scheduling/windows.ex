defmodule Ritmica.Scheduling.Windows do
  import Ritmica.Scheduling.Windows.WindowConflicts
  @moduledoc "Preview and commit bounded batches of manual availability changes."
  import Ecto.Query
  alias Ritmica.{Access, Audit, Permissions, Repo}

  alias Ritmica.Command

  alias Ritmica.Scheduling.{
    Calendar,
    Occupancy,
    Offers,
    Projection,
    Scope,
    Series,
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
