defmodule Ritmica.Scheduling.Scope do
  @moduledoc """
  Staff scope comes from current membership. A client scope takes an authenticated
  account ID from the server entry point and resolves explicitly linked cards only.
  """
  import Ecto.Query

  alias Ritmica.{Access, Blocks, Repo}
  alias Ritmica.Catalog.Performer
  alias Ritmica.Customers.Customer
  alias Ritmica.Identity.Membership
  alias Ritmica.Organizations.{Branch, Organization}

  def public_organization(slug) when is_binary(slug) do
    Access.found(Repo.get_by(Organization, slug: Organization.normalize_slug(slug)))
  end

  def public_organization(_), do: {:error, :not_found}

  def allow_public(organization_id) do
    case Blocks.lock_organization(organization_id, "FOR SHARE") do
      %Organization{catalog_public: true, enabled_blocks: blocks} ->
        if :online_booking in blocks, do: :ok, else: {:error, :block_disabled}

      _ ->
        {:error, :not_found}
    end
  end

  def branch(scope, organization_id, id, mode \\ :read, opts \\ [])

  def branch(scope, organization_id, id, mode, opts) when is_integer(id) do
    query =
      case scope do
        %Membership{} -> Access.branches(scope)
        _ -> from(b in Branch, where: b.organization_id == ^organization_id)
      end

    query =
      if scope in [:public, :classic, :guest] or match?({:customer, _}, scope),
        do: Branch.visible_for_booking(query),
        else: query

    query = from(b in with_schedule_mode(query), where: b.id == ^id)

    query =
      case mode do
        :read -> from(b in query, lock: fragment("FOR SHARE OF ?", b))
        :write -> from(b in query, lock: fragment("FOR NO KEY UPDATE OF ?", b))
      end

    Access.found(Repo.one(query, opts))
  end

  def branch(_, _, _, _, _), do: {:error, :not_found}

  def with_schedule_mode(query) do
    from(b in query,
      left_join: profile in Ritmica.Organizations.OwnerSetup,
      prefix: "public",
      on: profile.organization_id == b.organization_id and not is_nil(profile.setup_owner_id),
      left_join: org in Organization,
      prefix: "public",
      on: org.id == profile.organization_id,
      select_merge: %{
        schedule_mode: org.mode,
        opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)
      }
    )
  end

  def performer_allowed?(%Membership{} = member, id) do
    not Ritmica.Permissions.own_only?(member) or
      Repo.exists?(from(p in performers(member), where: p.id == ^id))
  end

  def performer_allowed?(_, _), do: true

  def performers(%Membership{} = member) do
    query = from(p in Performer, where: p.organization_id == ^member.organization_id)

    if Ritmica.Permissions.own_only?(member),
      do:
        from(p in query,
          where: p.account_id == ^member.account_id and is_nil(p.dismissed_at) and not p.archived
        ),
      else: query
  end

  def assigned?(branch, performer_id) do
    Ritmica.Catalog.Assignments.assigned?(
      branch.organization_id,
      :performer,
      performer_id,
      branch.id
    )
  end

  def lock_performers(organization_id, ids, mode, opts \\ []) do
    ids = Enum.uniq(ids)

    query =
      from(p in Performer,
        where: p.organization_id == ^organization_id and p.id in ^ids,
        order_by: p.id
      )

    query =
      case mode do
        :read -> from(p in query, lock: "FOR SHARE")
        :write -> from(p in query, lock: "FOR NO KEY UPDATE")
      end

    Repo.all(query, opts)
  end

  def customer({:customer, account_id}, organization_id, id)
      when is_integer(account_id) and is_integer(id) do
    Access.found(
      Repo.one(
        from(c in Customer,
          where:
            c.id == ^id and c.organization_id == ^organization_id and
              c.person_id in subquery(
                from(root in Customer,
                  where:
                    root.organization_id == ^organization_id and root.account_id == ^account_id,
                  select: root.id
                )
              ),
          lock: "FOR SHARE"
        )
      )
    )
  end

  def customer(_, _, _), do: {:error, :not_found}
end
