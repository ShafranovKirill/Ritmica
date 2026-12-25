defmodule Ritmica.Catalog.ServiceRead do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.{Offering, Service}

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
