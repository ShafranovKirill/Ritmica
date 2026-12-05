defmodule Ritmica.Repo.Migrations.AddClassicOffers do
  use Ecto.Migration

  @catalog_tables ~w(branches service_categories services performers offerings)

  def up do
    alter table(:offerings) do
      add :duration_minutes, :integer
    end

    create constraint(:offerings, :offering_positive_duration, check: "duration_minutes > 0")

    alter table(:services) do
      add :public_description, :text
    end

    alter table(:performers) do
      add :public_description, :text
    end

    create table(:public_catalog_revisions, primary_key: false) do
      add :organization_id, references(:organizations, on_delete: :delete_all), primary_key: true
      add :revision, :bigint, null: false
    end

    execute("CREATE SEQUENCE public_catalog_revision_seq")

    execute("""
    CREATE FUNCTION bump_public_catalog_revision() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE org_id bigint;
    BEGIN
      org_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.organization_id ELSE NEW.organization_id END;
      IF EXISTS (SELECT 1 FROM organizations WHERE id = org_id) THEN
        INSERT INTO public_catalog_revisions (organization_id, revision)
        VALUES (org_id, nextval('public_catalog_revision_seq'))
        ON CONFLICT (organization_id) DO UPDATE SET revision = nextval('public_catalog_revision_seq');
      END IF;
      RETURN NULL;
    END;
    $$
    """)

    for name <- @catalog_tables do
      execute("""
      CREATE TRIGGER public_catalog_revision
      AFTER INSERT OR UPDATE OR DELETE ON #{name}
      FOR EACH ROW EXECUTE FUNCTION bump_public_catalog_revision()
      """)
    end
  end

  def down do
    for name <- @catalog_tables, do: execute("DROP TRIGGER public_catalog_revision ON #{name}")
    execute("DROP FUNCTION bump_public_catalog_revision()")
    execute("DROP SEQUENCE public_catalog_revision_seq")
    drop table(:public_catalog_revisions)

    alter table(:performers) do
      remove :public_description
    end

    alter table(:services) do
      remove :public_description
    end

    drop constraint(:offerings, :offering_positive_duration)

    alter table(:offerings) do
      remove :duration_minutes
    end
  end
end
