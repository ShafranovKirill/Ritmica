defmodule Ritmica.Repo.Migrations.ScopePublicationsToForms do
  use Ecto.Migration

  def up do
    execute("""
    ALTER TABLE publications
      ADD COLUMN id bigserial,
      ADD COLUMN slug varchar(63) NOT NULL DEFAULT 'form',
      ADD COLUMN name varchar(120) NOT NULL DEFAULT 'Основная форма',
      ADD COLUMN legacy boolean NOT NULL DEFAULT true,
      ADD COLUMN archived_at timestamp(6),
      ADD COLUMN schema_version integer NOT NULL DEFAULT 1,
      DROP CONSTRAINT publications_pkey,
      ADD PRIMARY KEY (id),
      ADD UNIQUE (organization_id, id),
      ADD UNIQUE (organization_id, slug)
    """)

    create unique_index(:publications, [:organization_id], where: "legacy")

    alter table(:organizations) do
      add :primary_form_id, references(:publications, with: [id: :organization_id])
    end

    alter table(:publication_versions) do
      add :form_id, references(:publications, with: [organization_id: :organization_id])
      add :number, :bigint
      add :schema_version, :integer, null: false, default: 1
    end

    alter table(:client_flows) do
      add :form_id, references(:publications, with: [organization_id: :organization_id])
    end

    execute("""
    UPDATE publication_versions AS version
    SET form_id = page.id, number = ranked.number
    FROM publications AS page,
      (SELECT id, row_number() OVER (PARTITION BY organization_id ORDER BY id) AS number
       FROM publication_versions) AS ranked
    WHERE page.organization_id = version.organization_id AND ranked.id = version.id
    """)

    execute("""
    UPDATE client_flows AS flow SET form_id = page.id
    FROM publications AS page WHERE page.organization_id = flow.organization_id
    """)

    execute("""
    UPDATE organizations AS org SET primary_form_id = page.id
    FROM publications AS page WHERE page.organization_id = org.id AND page.version_id IS NOT NULL
    """)

    execute("""
    ALTER TABLE publication_versions
      ALTER COLUMN form_id SET NOT NULL,
      ALTER COLUMN number SET NOT NULL,
      ADD UNIQUE (form_id, number),
      ADD UNIQUE (organization_id, form_id, id)
    """)

    execute("""
    ALTER TABLE publications
      ADD CONSTRAINT publications_active_version_fkey
      FOREIGN KEY (organization_id, id, version_id)
      REFERENCES publication_versions (organization_id, form_id, id)
    """)

    drop index(:publication_versions, [:organization_id, :release_actor_id, :release_key])

    create unique_index(:publication_versions, [:form_id, :release_actor_id, :release_key],
             where: "release_key IS NOT NULL",
             name: :publication_versions_form_release_key
           )
  end

  def down do
    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM publications WHERE NOT legacy OR archived_at IS NOT NULL
                OR draft ? 'form_type' OR draft ? 'branch_ids')
         OR EXISTS (SELECT 1 FROM publication_versions WHERE content ? 'form_type' OR content ? 'branch_ids')
      THEN
        RAISE EXCEPTION 'Restore the pre-migration snapshot to downgrade after creating new forms';
      END IF;
    END $$;
    """)

    drop index(:publication_versions, [:form_id, :release_actor_id, :release_key],
           name: :publication_versions_form_release_key
         )

    create unique_index(
             :publication_versions,
             [:organization_id, :release_actor_id, :release_key],
             where: "release_key IS NOT NULL"
           )

    execute("ALTER TABLE publications DROP CONSTRAINT publications_active_version_fkey")

    alter table(:client_flows) do
      remove :form_id
    end

    alter table(:publication_versions) do
      remove :form_id
      remove :number
      remove :schema_version
    end

    alter table(:organizations) do
      remove :primary_form_id
    end

    drop index(:publications, [:organization_id], where: "legacy")

    execute("""
    ALTER TABLE publications
      DROP COLUMN id, DROP COLUMN slug, DROP COLUMN name, DROP COLUMN legacy,
      DROP COLUMN archived_at, DROP COLUMN schema_version,
      ADD PRIMARY KEY (organization_id)
    """)
  end
end
