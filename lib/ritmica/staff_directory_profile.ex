defmodule Ritmica.StaffDirectoryProfile do
  @moduledoc false

  import Ecto.Query
  alias Ritmica.{Access, Permissions, Repo}
  alias Ritmica.Catalog.{AssignmentRead, Offering, Performer, Service}
  alias Ritmica.Catalog.StaffSources.{Account, Invitation, Membership}

  def get(actor, org, scope, target) do
    permission = if scope == :network, do: :manage, else: :catalog

    Access.run(actor, org, permission, fn viewer ->
      with true <- viewer.role in [:owner, :admin],
           {:ok, visible} <- visible_branches(viewer, scope),
           {:ok, profile} <- profile(org, target, visible, scope) do
        {:ok, profile}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp visible_branches(viewer, :network), do: {:ok, Repo.all(Access.branches(viewer))}

  defp visible_branches(viewer, branch) do
    with {:ok, row} <- Access.branch(viewer, branch), do: {:ok, [row]}
  end

  defp profile(org, {:member, id}, visible, :network) do
    query =
      from(m in Membership,
        join: a in Account,
        on: a.id == m.account_id,
        where:
          m.organization_id == ^org and m.id == ^id and
            (is_nil(m.revoked_at) or not is_nil(m.dismissed_at)),
        select: {m, a.name}
      )

    with {member, name} <- Repo.one(query) do
      case Repo.one(
             from(p in Performer,
               where:
                 p.organization_id == ^org and p.account_id == ^member.account_id and
                   (is_nil(p.dismissed_at) or ^(not is_nil(member.dismissed_at)))
             )
           ) do
        nil ->
          # Intersect the displayed member’s assignments with branches visible to the viewer.
          assigned = %Access{
            id: member.id,
            account_id: member.account_id,
            organization_id: org,
            role: member.role,
            all_branches: member.all_branches
          }

          branch_ids = Repo.all(from(b in Access.branches(assigned), select: b.id))

          {:ok,
           %{
             name: name,
             role: Permissions.profile(member),
             pending: false,
             dismissed_at: member.dismissed_at,
             person: nil,
             branches: Enum.filter(visible, &(&1.id in branch_ids))
           }}

        person ->
          profile(org, {:performer, person.id}, visible, :network)
      end
    end
  end

  defp profile(org, {:performer, id}, visible, scope) do
    branch_ids = Enum.map(visible, & &1.id)

    assigned =
      Repo.all(
        from(a in "performer_branches",
          where:
            a.organization_id == ^org and a.performer_id == ^id and a.branch_id in ^branch_ids and
              a.active == true,
          select: a.branch_id
        )
      )

    with true <- scope == :network or scope in assigned,
         %Performer{} = person <-
           Repo.one(
             from(p in Performer,
               where: p.organization_id == ^org and p.id == ^id,
               select_merge: %{photo_data: p.photo_data}
             )
           ) do
      member =
        if person.account_id,
          do:
            Repo.one(
              from(m in Membership,
                where:
                  m.organization_id == ^org and m.account_id == ^person.account_id and
                    ((is_nil(m.revoked_at) and ^is_nil(person.dismissed_at)) or
                       not is_nil(m.dismissed_at))
              )
            )

      now = DateTime.utc_now()

      invitation =
        if !member,
          do:
            Repo.one(
              from(i in Invitation,
                where:
                  i.organization_id == ^org and
                    coalesce(i.studio_performer_id, i.performer_id) == ^id and
                    is_nil(i.revoked_at) and
                    is_nil(i.accepted_at) and i.expires_at > ^now,
                order_by: [desc: i.id],
                limit: 1
              )
            )

      access = member || invitation

      {:ok,
       %{
         name: person.name,
         role: access && Permissions.profile(access),
         pending: !is_nil(invitation),
         dismissed_at: person.dismissed_at,
         person: person,
         branches: Enum.filter(visible, &(&1.id in assigned))
       }}
    end
  end

  def services(actor, org, scope, person_id, page) do
    Access.run(actor, org, :catalog, fn viewer ->
      with true <-
             viewer.role in [:owner, :admin] and (scope != :network or viewer.role == :owner),
           {:ok, branches} <- visible_branches(viewer, scope) do
        ids = Enum.map(branches, & &1.id)

        query =
          from(o in Offering,
            as: :offering,
            join: s in Service,
            on: s.id == o.service_id,
            join: b in subquery(Ritmica.Organizations.Directory.branch_directory()),
            on: b.id == o.branch_id,
            where: ^AssignmentRead.available(:offering),
            where:
              o.organization_id == ^org and o.branch_id in ^ids and o.performer_id == ^person_id,
            order_by: [s.name, b.name, o.id],
            select: %{
              name: s.name,
              branch: b.name,
              price_minor: o.price_minor,
              currency: o.currency,
              duration: coalesce(o.duration_minutes, s.duration_minutes)
            }
          )

        {:ok, Ritmica.ListPage.read(query, page)}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  def visits(actor, org, scope, person_id, period, page) when period in [:past, :upcoming] do
    Access.run(actor, org, :journal, fn viewer ->
      with true <-
             viewer.role in [:owner, :admin] and (scope != :network or viewer.role == :owner),
           {:ok, branches} <- visible_branches(viewer, scope) do
        ids = Enum.map(branches, & &1.id)
        now = DateTime.utc_now()

        query =
          from(v in subquery(Ritmica.ReservationFacts.performer_visits(org, ids, person_id)),
            join: s in Service,
            on: s.id == v.service_id,
            join: b in subquery(Ritmica.Organizations.Directory.branch_directory()),
            on: b.id == v.branch_id,
            select: %{
              id: v.id,
              starts_at: v.starts_at,
              service: s.name,
              branch: b.name,
              zone: b.time_zone,
              ends_at: v.ends_at,
              session_id: v.session_id,
              attendance_changed_at: v.attendance_changed_at,
              attendance: v.attendance,
              status: v.status,
              payment_hold: v.payment_hold
            }
          )

        query =
          case period do
            :past ->
              from([v] in query,
                where: v.ends_at <= ^now,
                order_by: [desc: v.starts_at, desc: v.id]
              )

            :upcoming ->
              from([v] in query, where: v.ends_at > ^now, order_by: [v.starts_at, v.id])
          end

        {:ok, Ritmica.ListPage.read(query, page)}
      else
        _ -> {:error, :not_found}
      end
    end)
  end
end
