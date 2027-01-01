defmodule Ritmica.Catalog.AssignmentRead do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.{Performer, Service}

  def list(actor, org, kind) do
    with {:ok, rows} <- pairs(actor, org, kind), do: {:ok, group(rows)}
  end

  def group(rows), do: Enum.group_by(rows, &elem(&1, 0), &elem(&1, 1))

  def pairs(actor, org, kind) do
    Access.run(actor, org, permission(kind), fn _ ->
      {table, key, _} = scope(kind)

      rows =
        Repo.all(
          from(a in table,
            where: a.organization_id == ^org and a.active == true,
            select: {field(a, ^key), a.branch_id}
          )
        )

      {:ok, rows}
    end)
  end

  def permission(:service), do: :network_catalog
  def permission(:performer), do: :manage

  def assigned?(org, kind, id, branch, opts \\ []) do
    {table, key, _} = scope(kind)

    Repo.exists?(
      where(rows(table, key, org, id), [a], a.branch_id == ^branch and a.active == true),
      opts
    )
  end

  # The primary key guarantees one row per company, performer and location.
  def all_assigned?(org, ids, branch, timeout) do
    query =
      from(a in "performer_branches",
        where:
          a.organization_id == ^org and a.branch_id == ^branch and
            a.performer_id in ^ids and a.active == true,
        select: count()
      )

    Repo.one(query, timeout: timeout) == length(ids)
  end

  def performers(%Access{} = member) do
    query = from(p in Performer, where: p.organization_id == ^member.organization_id)

    if Ritmica.Permissions.own_only?(member),
      do:
        from(p in query,
          where: p.account_id == ^member.account_id and is_nil(p.dismissed_at) and not p.archived
        ),
      else: query
  end

  def available(binding) do
    performer =
      from(a in "performer_branches",
        where:
          a.organization_id == parent_as(^binding).organization_id and
            a.branch_id == parent_as(^binding).branch_id and
            a.performer_id == parent_as(^binding).performer_id and a.active == true,
        select: 1
      )

    service =
      from(a in "service_branches",
        join: s in Service,
        on: s.id == a.service_id,
        left_join: pref in "branch_category_settings",
        on: pref.branch_id == a.branch_id and pref.category_id == s.category_id,
        where:
          a.organization_id == parent_as(^binding).organization_id and
            a.branch_id == parent_as(^binding).branch_id and
            a.service_id == parent_as(^binding).service_id and a.active == true and
            a.visible == true and coalesce(pref.visible, true),
        select: 1
      )

    dynamic(exists(subquery(performer)) and exists(subquery(service)))
  end

  def rows(table, key, org, id) do
    from(a in table, where: a.organization_id == ^org and field(a, ^key) == ^id)
  end

  def scope(:performer), do: {"performer_branches", :performer_id, Performer}
  def scope(:service), do: {"service_branches", :service_id, Service}
end
