defmodule Ritmica.Organizations.Registry do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Access
  alias Ritmica.Repo
  alias Ritmica.OrganizationStorage
  alias Ritmica.Identity.Membership
  alias Ritmica.Organizations.Branch
  alias Ritmica.Organizations.Organization

  def list_for_operator(actor) do
    Access.run_operator(actor, fn ->
      query =
        from(o in Organization,
          order_by: o.id,
          select: map(o, [:id, :name, :slug, :mode, :enabled_blocks, :catalog_public])
        )

      {:ok, Repo.all(query)}
    end)
  end

  def operator_registry(actor, organization_id \\ nil), do: registry(actor, organization_id, nil)
  def operator_page(actor, term, page), do: registry(actor, nil, {String.trim(term), page})

  defp registry(actor, organization_id, criteria) do
    Access.run_operator(actor, fn ->
      branches =
        from(b in Branch, where: b.default, select: %{org: b.organization_id, name: b.name})

      query =
        from(o in Organization,
          as: :organization,
          join: route in "organization_routes",
          prefix: "platform",
          on: route.organization_id == o.id,
          left_join: b in subquery(branches),
          on: b.org == o.id,
          left_join: p in Ritmica.Publication.Page,
          on: p.organization_id == o.id and p.id == o.primary_form_id,
          left_join: v in Ritmica.Publication.Version,
          on: v.id == p.version_id,
          order_by: [asc: o.name, asc: o.id],
          select: %{
            id: o.id,
            name: o.name,
            mode: o.mode,
            storage: route.source,
            public?: o.catalog_public,
            branch: b.name,
            owner_access:
              exists(
                from(m in Membership,
                  where:
                    m.organization_id == parent_as(:organization).id and m.role == :owner and
                      is_nil(m.revoked_at)
                )
              ),
            published_url: fragment("CASE WHEN ? THEN ? END", o.catalog_public, v.release_url),
            online: :online_booking in o.enabled_blocks
          }
        )

      query = if organization_id, do: where(query, [o], o.id == ^organization_id), else: query

      case criteria do
        nil ->
          {:ok, Enum.map(Repo.all(query), &registry_row/1)}

        {term, page} ->
          query = where(query, [o], fragment("strpos(lower(?), lower(?)) > 0", o.name, ^term))
          result = Ritmica.ListPage.read(query, page)
          {:ok, %{result | rows: Enum.map(result.rows, &registry_row/1)}}
      end
    end)
  end

  defp registry_row(%{storage: "studio", id: org, public?: public?} = row) do
    details =
      OrganizationStorage.run(org, fn ->
        branch =
          Repo.one(
            from(b in Branch,
              where: b.organization_id == ^org and b.default,
              select: b.name
            )
          )

        published_url =
          with true <- public?,
               {:ok, _, version} <- Ritmica.Publication.PublishedForm.active(org, :primary),
               do: version.release_url,
               else: (_ -> nil)

        {:ok, %{branch: branch, published_url: published_url}}
      end)

    details =
      case details do
        {:ok, values} -> values
        _ -> %{branch: nil, published_url: nil}
      end

    row |> Map.merge(details) |> Map.drop([:storage, :public?])
  end

  defp registry_row(row), do: Map.drop(row, [:storage, :public?])

  def get_for_operator(actor, organization_id) when is_integer(organization_id) do
    Access.run_operator(actor, fn ->
      Access.found(Repo.get(Organization, organization_id))
    end)
  end

  def branches_for_operator(actor, organization_id),
    do: operator_branches(actor, organization_id, nil)

  def branch_page(actor, organization_id, page, selected),
    do: operator_branches(actor, organization_id, {page, selected})

  defp operator_branches(actor, organization_id, criteria) do
    Access.run_operator(actor, fn ->
      OrganizationStorage.for_organization(organization_id, fn context ->
        query =
          from(b in Branch,
            where: b.organization_id == ^organization_id,
            order_by: [desc: b.default, asc: b.name, asc: b.id],
            select: map(b, [:id, :name, :address, :time_zone, :phone, :default])
          )

        opts = [prefix: OrganizationStorage.prefix(context)]

        case criteria do
          nil ->
            {:ok, Repo.all(query, opts)}

          {page, id} ->
            result = Ritmica.ListPage.read(query, page, opts)
            selected = if id, do: Repo.get(query, id, opts)
            {:ok, Map.put(result, :selected, selected)}
        end
      end)
    end)
  end
end
