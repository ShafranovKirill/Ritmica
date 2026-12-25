defmodule Ritmica.Catalog.ServiceStaff do
  @moduledoc "Saves the selected branch performers alongside a service card."
  import Ecto.Query

  alias Ritmica.{Access, Audit, Catalog, Repo}
  alias Ritmica.Catalog.{Assignments, Offering, Service}

  # Keep the saved rates visible when a withdrawn branch is selected again.
  def network_terms(_, _, nil), do: {:ok, %{}}

  def network_terms(actor, org, service_id) do
    Access.run(actor, org, :network_catalog, fn member ->
      branches = from(b in Access.branches(member), select: b.id)

      terms =
        Repo.all(
          from(o in Offering,
            where:
              o.organization_id == ^org and
                o.service_id == ^service_id and o.branch_id in subquery(branches)
          )
        )

      {:ok, Enum.group_by(terms, & &1.branch_id)}
    end)
  end

  # Service and category visibility can pause a configured assignment.
  def placements(actor, org, service_id, scope) do
    permission = if scope == :network, do: :network_catalog, else: :catalog

    Access.run(actor, org, permission, fn member ->
      locations = Access.branches(member)
      locations = if scope == :network, do: locations, else: where(locations, [b], b.id == ^scope)

      locations =
        from(b in locations,
          select: %{
            id: b.id,
            organization_id: b.organization_id,
            booking_visible:
              fragment("coalesce((to_jsonb(?) ->> 'booking_visible')::boolean,true)", b)
          }
        )

      staff_access =
        if scope == :network, do: Access.authorize(actor, org, :catalog), else: {:ok, member}

      {staff_member, readable?} =
        case staff_access do
          {:ok, staff_member} -> {staff_member, true}
          _ -> {member, false}
        end

      staff_branches =
        from(b in Access.branches(staff_member), where: ^readable?, select: %{id: b.id})

      assigned =
        from(p in Ritmica.Catalog.ScheduleStaff.performers(staff_member),
          join: pa in "performer_branches",
          on:
            pa.performer_id == p.id and pa.organization_id == p.organization_id and
              pa.active == true,
          join: o in Offering,
          on:
            o.performer_id == p.id and o.organization_id == p.organization_id and
              o.branch_id == pa.branch_id,
          where:
            ^readable? and o.service_id == ^service_id and is_nil(p.dismissed_at) and
              not p.dismissed and
              not p.archived,
          select: %{
            branch_id: pa.branch_id,
            id: p.id,
            name: p.name,
            public: o.public,
            booking_visible: p.booking_visible
          }
        )

      rows =
        Repo.all(
          from(a in "service_branches",
            join: s in Service,
            on: s.id == a.service_id and s.organization_id == a.organization_id,
            join: b in subquery(locations),
            on: b.id == a.branch_id and b.organization_id == a.organization_id,
            left_join: category in "branch_category_settings",
            on: category.category_id == s.category_id and category.branch_id == a.branch_id,
            left_join: readable in subquery(staff_branches),
            on: readable.id == a.branch_id,
            left_join: staff in subquery(assigned),
            on: staff.branch_id == readable.id,
            where: a.organization_id == ^org and a.service_id == ^service_id and a.active == true,
            select: {
              a.branch_id,
              %{
                staff_readable: not is_nil(readable.id),
                location_visible: b.booking_visible,
                service_visible: a.visible,
                category_visible: coalesce(category.visible, true)
              },
              %{
                id: staff.id,
                name: staff.name,
                public: staff.public,
                booking_visible: staff.booking_visible
              }
            }
          )
        )

      {:ok,
       rows
       |> Enum.group_by(&elem(&1, 0))
       |> Map.new(fn {id, [{_, settings, _} | _] = rows} ->
         people = for {_, _, %{id: staff_id} = person} <- rows, is_integer(staff_id), do: person
         {id, Map.put(settings, :people, Enum.sort_by(people, &{&1.name, &1.id}))}
       end)}
    end)
  end

  # Called inside the service-card transaction before locking/updating the service itself.
  # Import and assignment writers also acquire branch locks before the service lock.
  def lock_branches(_, _, _, []), do: :ok

  def lock_branches(actor, org, branch, rows) when is_map(rows),
    do: lock_branches(actor, org, branch, Map.values(rows))

  def lock_branches(actor, org, branch, rows) when is_list(rows) do
    targets =
      Enum.map(rows, fn
        row when is_map(row) -> id(branch || row["branch_id"])
        _ -> nil
      end)

    permission = if is_nil(branch), do: :network_catalog, else: :edit_branch

    with false <- nil in targets,
         {:ok, member} <- Access.authorize(actor, org, permission) do
      targets
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.reduce_while(:ok, fn target, :ok ->
        case Assignments.lock_branch(member, target) do
          {:ok, _} -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    else
      true -> {:error, :invalid_selection}
      error -> error
    end
  end

  def lock_branches(_, _, _, _), do: {:error, :invalid_selection}

  def save(actor, org, branch, %Service{organization_id: org} = service, rows)
      when is_map(rows),
      do: save(actor, org, branch, service, Map.values(rows))

  def save(_, org, _, %Service{organization_id: org} = service, []), do: {:ok, service}

  def save(actor, org, branch, %Service{organization_id: org, id: service_id}, rows)
      when is_list(rows) do
    permission = if is_nil(branch), do: :network_catalog, else: :edit_branch

    Access.run(actor, org, permission, fn _ ->
      with :ok <- lock_branches(actor, org, branch, rows),
           {:ok, service} <- locked_service(org, service_id),
           true <- service.owner_branch_id == branch or service.unified do
        Enum.reduce_while(rows, {:ok, service}, fn row, result ->
          case save_row(actor, org, branch, service, row) do
            {:ok, _} ->
              {:cont, result}

            {:error, %Ecto.Changeset{} = invalid} ->
              fields = %{
                price_minor: :staff_price,
                duration_minutes: :staff_duration,
                currency: :staff_currency
              }

              errors =
                Enum.map(invalid.errors, fn {key, message} ->
                  {Map.get(fields, key, key), message}
                end)

              {:halt, {:error, %{invalid | errors: errors}}}

            error ->
              {:halt, error}
          end
        end)
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def save(_, _, _, _, _), do: {:error, :invalid_selection}

  defp save_row(actor, org, branch, service, %{"selected" => "removed"} = row) do
    target = branch || id(row["branch_id"])

    with performer when is_integer(performer) <- id(row["performer_id"]),
         offering <-
           Repo.get_by(Offering,
             organization_id: org,
             branch_id: target,
             service_id: service.id,
             performer_id: performer
           ),
         :ok <- Repo.check_revision(offering, row["revision"]),
         {:ok, removed} <- Repo.delete(offering),
         {:ok, _} <- Audit.record(actor, org, "offering.removed", removed.id, target) do
      {:ok, removed}
    else
      nil -> {:error, :invalid_selection}
      error -> error
    end
  end

  defp save_row(actor, org, branch, service, row) when is_map(row) do
    target = branch || id(row["branch_id"])
    performer = id(row["performer_id"])

    with true <- is_integer(target) and is_integer(performer),
         :ok <- ensure_network_assignment(actor, org, branch, target, service.id) do
      inherit? = row["price_minor"] in [nil, ""]
      expected = if row["revision"] in [nil, "", "new"], do: :new, else: row["revision"]

      attrs = %{
        duration_minutes: row["duration_minutes"],
        price_minor: if(inherit?, do: service.price_min_minor, else: row["price_minor"]),
        inherits_price: inherit?
      }

      attrs =
        cond do
          inherit? ->
            Map.put(attrs, :currency, "RUB")

          is_nil(branch) and Map.has_key?(row, "currency") ->
            Map.put(attrs, :currency, row["currency"])

          true ->
            attrs
        end

      if is_nil(branch) do
        attrs =
          if Map.has_key?(row, "public"), do: Map.put(attrs, :public, row["public"]), else: attrs

        Catalog.save_network_offering(actor, org, target, performer, service.id, attrs, expected)
      else
        Catalog.save_branch_offering(
          actor,
          org,
          branch,
          performer,
          service.id,
          attrs,
          expected,
          false
        )
      end
    else
      false -> {:error, :invalid_selection}
      error -> error
    end
  end

  defp save_row(_, _, _, _, _), do: {:error, :invalid_selection}

  defp locked_service(org, id) do
    Access.found(
      Repo.one(
        from(s in Service,
          where: s.organization_id == ^org and s.id == ^id,
          lock: "FOR NO KEY UPDATE"
        )
      )
    )
  end

  defp ensure_network_assignment(_, _, branch, _, _) when is_integer(branch), do: :ok

  defp ensure_network_assignment(actor, org, nil, branch, service_id) do
    with {:ok, _} <- Access.authorize(actor, org, :network_catalog),
         do: Assignments.assign_legacy_service(actor, org, service_id, branch)
  end

  defp id(value) when is_integer(value) and value > 0 and value <= 9_223_372_036_854_775_807,
    do: value

  defp id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 -> id
      _ -> nil
    end
  end

  defp id(_), do: nil
end
