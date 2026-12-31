defmodule Ritmica.Organizations.Registry do
  @moduledoc false
  import Ecto.Query
  require Ritmica.Search
  alias Ritmica.Access
  alias Ritmica.Repo
  alias Ritmica.OrganizationStorage
  alias Ritmica.Organizations.RegistrySources.{Owner, Page, Version}
  alias Ritmica.Organizations.Branch
  alias Ritmica.Organizations.Organization

  def list_for_operator(actor) do
    Access.run_operator(actor, fn ->
      query =
        from(o in Organization,
          order_by: o.id,
          select: map(o, [:id, :name, :slug, :mode, :enabled_blocks, :catalog_public])
        )

      rows = Repo.all(query)
      with :ok <- verify_companies(actor, rows), do: {:ok, rows}
    end)
  end

  def operator_registry(actor, organization_id \\ nil), do: registry(actor, organization_id, nil)

  def operator_page(actor, term, page),
    do:
      if(Ritmica.TextValidation.optional_text?(term, 160),
        do: registry(actor, nil, {String.trim(term || ""), page}),
        else: {:error, :invalid_filters}
      )

  defp verify_companies(actor, rows) do
    Ritmica.RelationRead.references(
      Ritmica.Organizations.RelationDirectory,
      {:organizations, :operator_companies},
      {:account, actor},
      :company,
      rows
    )
  end

  defp registry(_, id, _) when not is_nil(id) and id not in 1..9_223_372_036_854_775_807,
    do: {:error, :invalid_filters}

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
          left_join: p in Page,
          on: p.organization_id == o.id and p.id == o.primary_form_id,
          left_join: v in Version,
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
                from(m in Owner,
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
          rows = Repo.all(query)
          with :ok <- verify_companies(actor, rows), do: {:ok, Enum.map(rows, &registry_row/1)}

        {term, page} ->
          query = where(query, [o], Ritmica.Search.contains_ci(o.name, ^term))
          result = Ritmica.ListPage.read(query, page)

          with :ok <- verify_companies(actor, result.rows),
               do: {:ok, %{result | rows: Enum.map(result.rows, &registry_row/1)}}
      end
    end)
  end

  defp registry_row(%{storage: "studio", id: org, public?: public?} = row) do
    details =
      OrganizationStorage.for_organization(org, fn context ->
        Repo.with_organization(context, fn ->
          branch =
            Repo.one(
              from(b in Branch,
                where: b.organization_id == ^org and b.default,
                select: b.name
              )
            )

          published_url =
            with true <- public?,
                 %{} = version <- locked_release(org, context),
                 do: version.release_url,
                 else: (_ -> nil)

          {:ok, %{branch: branch, published_url: published_url}}
        end)
      end)

    details =
      case details do
        {:ok, values} -> values
        _ -> %{branch: nil, published_url: nil}
      end

    row |> Map.merge(details) |> Map.drop([:storage, :public?])
  end

  defp registry_row(row), do: Map.drop(row, [:storage, :public?])

  defp locked_release(org, %{source: :studio, primary_form_id: id}), do: release(org, id)

  defp locked_release(org, %{source: :legacy}),
    do: release(org, Repo.get!(Organization, org).primary_form_id)

  # The locked route selects the current studio schema. Legacy organizations keep the
  # primary page on the public organization record.
  def primary_release(%{id: org, primary_form_id: id}), do: release(org, id)

  def primary_release(org) do
    route =
      Repo.one(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.organization_id == ^org,
          select: {r.source, r.primary_form_id}
        )
      )

    id =
      case route do
        {"studio", id} -> id
        _ -> Repo.get!(Organization, org).primary_form_id
      end

    release(org, id)
  end

  defp release(org, id) do
    if id do
      Repo.one(
        from(p in Page,
          join: v in Version,
          on:
            v.id == p.version_id and v.form_id == p.id and v.organization_id == p.organization_id,
          where: p.organization_id == ^org and p.id == ^id and is_nil(p.archived_at),
          select: %{release_url: v.release_url}
        )
      )
    end
  end

  def get_for_operator(actor, organization_id) when is_integer(organization_id) do
    Access.run_operator(actor, fn ->
      with {:ok, org} <-
             Access.found(
               Repo.get(
                 from(o in Organization, select_merge: %{booking_english: o.booking_english}),
                 organization_id
               )
             ) do
        if Ritmica.RelationRead.enabled?(:d) do
          q = %{key: {:organizations, :operator_company}, scope: :company}

          with :ok <-
                 Ritmica.RelationRead.exists(
                   Ritmica.Organizations.RelationDirectory,
                   q,
                   {:account, actor},
                   {:company, org.id},
                   true
                 ),
               do: {:ok, org}
        else
          {:ok, org}
        end
      end
    end)
  end

  def branches_for_operator(actor, organization_id),
    do: operator_branches(actor, organization_id, nil)

  def branch_page(actor, organization_id, page, selected)
      when organization_id in 1..9_223_372_036_854_775_807 and
             (is_nil(selected) or selected in 1..9_223_372_036_854_775_807),
      do: operator_branches(actor, organization_id, {page, selected})

  def branch_page(_, _, _, _), do: {:error, :invalid_filters}

  defp verify_locations(org, rows) do
    Ritmica.RelationRead.references(
      Ritmica.Organizations.RelationDirectory,
      {:organizations, :operator_locations},
      {:company, org},
      :location,
      rows
    )
  end

  defp operator_branches(actor, organization_id, criteria) do
    Access.run_operator(actor, fn ->
      OrganizationStorage.for_organization(organization_id, fn context ->
        query =
          from(b in Branch,
            where: b.organization_id == ^organization_id,
            order_by: [desc: b.default, asc: b.name, asc: b.id],
            select:
              map(b, [
                :id,
                :name,
                :address,
                :time_zone,
                :phone,
                :default,
                :instagram_url,
                :vk_url,
                :telegram_url,
                :yandex_url
              ])
          )

        opts = [prefix: OrganizationStorage.prefix(context)]

        case criteria do
          nil ->
            rows = Repo.all(query, opts)
            with :ok <- verify_locations(organization_id, rows), do: {:ok, rows}

          {page, id} ->
            result = Ritmica.ListPage.read(query, page, opts)
            selected = if id, do: Repo.get(query, id, opts)

            with :ok <- verify_locations(organization_id, result.rows),
                 :ok <- verify_locations(organization_id, List.wrap(selected)) do
              {:ok, Map.put(result, :selected, selected)}
            end
        end
      end)
    end)
  end
end
