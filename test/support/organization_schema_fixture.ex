defmodule Ritmica.OrganizationSchemaFixture do
  @moduledoc false

  import Ecto.Query

  alias Ritmica.{OrganizationMigrator, OrganizationStorage, Repo}

  @baseline Path.expand("../../priv/organization_storage/v1.sql", __DIR__)
  @external_resource @baseline
  @statements @baseline |> File.read!() |> String.split("\n-- statement\n")
  @version 1

  @ownership_file Path.expand("../../priv/organization_storage/tables.tsv", __DIR__)
  @external_resource @ownership_file
  @local_org_tables @ownership_file
                    |> File.read!()
                    |> String.split("\n", trim: true)
                    |> Enum.map(&String.split(&1, "\t"))
                    |> Enum.filter(fn [_, location, rule] ->
                      (location == "studio" and rule == "direct") or
                        (location == "split" and String.starts_with?(rule, "optional:"))
                    end)
                    |> Enum.map(&hd/1)

  # Build a version-one schema to exercise historical upgrades.
  def create(organization_id, opts \\ []) do
    Repo.transact(fn ->
      with {:ok, %{source: "legacy", schema_version: nil}} <-
             OrganizationStorage.lock_route(organization_id, :transition) do
        install_baseline(organization_id, Keyword.get(opts, :application_role))
        update_route(organization_id, schema_version: @version)
        {:ok, @version}
      else
        {:ok, _} -> {:error, :organization_schema_registered}
        error -> error
      end
    end)
  end

  def create_current(organization_id) do
    Repo.transact(fn ->
      with {:ok, @version} <- create(organization_id),
           {:ok, version} <- OrganizationMigrator.advance_history(organization_id) do
        update_route(organization_id, source: "studio", schema_version: version)
        {:ok, version}
      end
    end)
  end

  defp install_baseline(organization_id, application_role) do
    if not Repo.in_transaction?(),
      do: raise(ArgumentError, "schema creation requires a transaction")

    prefix = OrganizationStorage.studio_prefix(organization_id)

    for statement <- @statements do
      Repo.query!(String.replace(statement, "__studio__", prefix))
    end

    for table <- @local_org_tables do
      Repo.query!("""
      ALTER TABLE #{prefix}.#{table}
      ADD CONSTRAINT studio_owner CHECK (organization_id IS NOT NULL AND organization_id = #{organization_id})
      """)
    end

    Repo.query!("""
    CREATE UNIQUE INDEX payment_stores_one_active
    ON #{prefix}.payment_stores (organization_id) WHERE active
    """)

    Repo.query!("""
    CREATE TABLE #{prefix}.schema_migrations (
      version bigint PRIMARY KEY, inserted_at timestamp(0) without time zone
    )
    """)

    Repo.query!(
      "INSERT INTO #{prefix}.schema_migrations (version, inserted_at) VALUES ($1, timezone('UTC', now()))",
      [@version]
    )

    grant_application_access(organization_id, application_role)
  end

  defp update_route(organization_id, changes) do
    from(r in "organization_routes",
      prefix: "platform",
      where: r.organization_id == ^organization_id
    )
    |> Repo.update_all(set: changes)
  end

  defp grant_application_access(_, nil), do: :ok

  defp grant_application_access(organization_id, role) when is_binary(role) do
    prefix = OrganizationStorage.studio_prefix(organization_id)
    %{rows: [[role_identifier]]} = Repo.query!("SELECT quote_ident($1)", [role])

    Repo.query!("GRANT USAGE ON SCHEMA #{prefix} TO #{role_identifier}")

    Repo.query!(
      "GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA #{prefix} TO #{role_identifier}"
    )

    Repo.query!(
      "REVOKE INSERT, UPDATE, DELETE ON #{prefix}.schema_migrations FROM #{role_identifier}"
    )

    Repo.query!("GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA #{prefix} TO #{role_identifier}")
  end
end
