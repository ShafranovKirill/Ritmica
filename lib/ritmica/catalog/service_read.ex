defmodule Ritmica.Catalog.ServiceRead do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, OrganizationStorage, Repo, Spaces}
  alias Ritmica.Catalog.{Assignments, Offering, ScheduleStaff, Service}

  def service_space_options(actor, org, scope) do
    permission = if scope == :network, do: :network_catalog, else: :edit_branch

    Access.run(actor, org, permission, fn member ->
      query = Access.branches(member)
      query = if scope == :network, do: query, else: where(query, [b], b.id == ^scope)
      branches = Repo.all(select(query, [b], {b.id, b.name}))

      with {:ok, options} <- Spaces.editor_options(org, Enum.map(branches, &elem(&1, 0)), scope) do
        {:ok, %{branches: branches, options: options}}
      end
    end)
  end

  def branch_service_definitions(actor, org, branch_id) do
    with_assignments(actor, org, branch_id, :branch_settings, fn member, branch ->
      query =
        from([s, a] in services(member, branch),
          select_merge: %{photo_data: s.photo_data, branch_visible: a.visible}
        )

      {:ok, Repo.all(with_details(query))}
    end)
  end

  def branch_performers(actor, org, branch_id, opts \\ []) do
    with_assignments(actor, org, branch_id, :catalog, fn member, branch ->
      query =
        from(p in staff(member, branch, opts[:include_dismissed] == true),
          select_merge: %{schedule_color: fragment("to_jsonb(?) ->> 'schedule_color'", p)}
        )

      {:ok, Repo.all(query)}
    end)
  end

  defp with_assignments(actor, org, id, policy, fun) do
    Access.run(actor, org, policy, fn member ->
      with {:ok, branch} <- Access.branch(member, id), do: fun.(member, branch)
    end)
  end

  defp services(member, branch) do
    from(s in Service,
      join: a in "service_branches",
      on: a.service_id == s.id and a.organization_id == s.organization_id,
      where:
        s.organization_id == ^member.organization_id and a.branch_id == ^branch.id and
          a.active == true,
      order_by: [s.name, s.id]
    )
  end

  defp staff(member, branch, include_dismissed) do
    from(p in ScheduleStaff.performers(member),
      where: is_nil(p.dismissed_at) or ^include_dismissed,
      join: a in "performer_branches",
      on: a.performer_id == p.id and a.organization_id == p.organization_id,
      where: a.branch_id == ^branch.id and a.active == true,
      order_by: p.name
    )
  end

  def relation_rows(actor, org, id, :location_services, _, n, pos) do
    with_assignments(actor, org, id, :branch_settings, fn member, branch ->
      query =
        from([s, a] in services(member, branch),
          select: %{id: s.id, name: s.name, branch_visible: a.visible}
        )

      named_page(query, n, pos)
    end)
  end

  def relation_rows(actor, org, id, :location_performers, %{include_dismissed: flag}, n, pos)
      when is_boolean(flag) do
    with_assignments(actor, org, id, :catalog, fn member, branch ->
      query =
        from(p in staff(member, branch, flag), order_by: p.id, select: %{id: p.id, name: p.name})

      named_page(query, n, pos)
    end)
  end

  def relation_rows(actor, org, id, :location_offerings, _, n, pos) do
    with_branch_offerings(actor, org, id, fn query, opts ->
      after_id = if pos, do: hd(pos.values), else: 0

      page =
        from(o in query,
          where: o.id > ^after_id,
          limit: ^(n + 1),
          select: map(o, [:id, :performer_id, :service_id, :price_minor, :currency])
        )

      {:ok, Repo.all(page, opts)}
    end)
  end

  defp named_page(query, n, pos) do
    query =
      case pos do
        nil ->
          query

        %{values: [name, id]} ->
          where(query, [s], s.name > ^name or (s.name == ^name and s.id > ^id))
      end

    {:ok, Repo.all(limit(query, ^(n + 1)))}
  end

  def list_offerings(actor, organization_id, branch_id) do
    with_branch_offerings(actor, organization_id, branch_id, fn query, opts ->
      {:ok, Repo.all(query, opts)}
    end)
  end

  def with_branch_offerings(actor, organization_id, branch_id, callback) do
    Ritmica.Access.for_account(actor, organization_id, :catalog, fn context, membership ->
      opts = [prefix: OrganizationStorage.prefix(context)]

      with {:ok, branch} <- Access.branch(membership, branch_id, opts) do
        callback.(branch_offerings(membership, branch), opts)
      end
    end)
  end

  def branch_offerings(membership, branch) do
    organization_id = membership.organization_id

    query =
      from(o in Offering,
        as: :offering,
        where: ^Assignments.available(:offering),
        where: o.organization_id == ^organization_id and o.branch_id == ^branch.id,
        order_by: o.id
      )

    restrict_offerings(query, membership)
  end

  def restrict_offerings(query, %Access{role: :performer} = member) do
    from(offer in query,
      join: p in subquery(ScheduleStaff.performers(member)),
      on: p.id == offer.performer_id and p.organization_id == offer.organization_id
    )
  end

  def restrict_offerings(query, _), do: query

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

  def with_terms(query) do
    from(s in query,
      select_merge: %{
        payment_modes: fragment("to_jsonb(?) -> 'payment_modes'", s),
        active_pass_only:
          fragment("coalesce((to_jsonb(?) ->> 'active_pass_only')::boolean,false)", s)
      }
    )
  end

  def with_details(query) do
    from(s in with_terms(query),
      select_merge: %{
        preparation: fragment("to_jsonb(?) ->> 'preparation'", s),
        schedule_color: fragment("to_jsonb(?) ->> 'schedule_color'", s),
        booking_policy: fragment("to_jsonb(?) -> 'booking_policy'", s),
        gallery:
          fragment(
            "coalesce(nullif(to_jsonb(?) -> 'gallery','[]'::jsonb),CASE WHEN ? IS NOT NULL THEN jsonb_build_array(jsonb_build_object('id','legacy','data',?)) ELSE '[]'::jsonb END)",
            s,
            s.photo_data,
            s.photo_data
          )
      }
    )
  end

  def apply_policy(branch, id, lock? \\ false)

  def apply_policy(branch, id, lock?) when is_integer(id) do
    query =
      from(s in Service,
        where: s.organization_id == ^branch.organization_id and s.id == ^id,
        select: fragment("to_jsonb(?) -> 'booking_policy'", s)
      )

    policy = Repo.one(if lock?, do: lock(query, "FOR SHARE"), else: query)
    Map.merge(branch, Service.effective_policy(branch, %{booking_policy: policy}))
  end

  def apply_policy(branch, _, _), do: branch

  def attach_types(org, services) do
    ids =
      for s <- services,
          s.organization_id == org,
          s.active_pass_only || "pass" in (s.payment_modes || []),
          do: s.id

    types =
      case ids do
        [] ->
          %{}

        _ ->
          from(t in "service_pass_types",
            where: t.organization_id == ^org and t.service_id in ^ids,
            order_by: [t.service_id, t.benefit_type_id],
            select: {t.service_id, t.benefit_type_id}
          )
          |> Repo.all(
            prefix: Repo.organization_prefix() || Ecto.get_meta(hd(services), :prefix) || "public"
          )
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      end

    Enum.map(services, fn %{organization_id: ^org} = s ->
      %{s | pass_type_ids: Map.get(types, s.id, [])}
    end)
  end
end
