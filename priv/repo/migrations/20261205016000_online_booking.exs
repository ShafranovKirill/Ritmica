defmodule Ritmica.Repo.Migrations.OnlineBooking do
  use Ecto.Migration

  def up do
    scope_publications_to_forms()
    add_classic_offers()
    create_booking_media()
    register_public_booking_addresses()
    add_booking_seats()
    create_booking_funnel()
    add_booking_editor_fields()
    create_booking_reservations()
  end

  defp scope_publications_to_forms do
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

  @catalog_tables ~w(branches service_categories services performers offerings)

  defp add_classic_offers do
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

  defp create_booking_media do
    create table(:booking_media, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :form_id, references(:publications, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :attached_at, :utc_datetime_usec
      add :band, :binary, null: false
      add :original, :binary, null: false
      add :small, :binary, null: false
      add :medium, :binary, null: false
      add :large, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:booking_media, [:form_id])
    create index(:booking_media, [:inserted_at])
  end

  defp register_public_booking_addresses do
    alter table(:organizations) do
      add :requested_site_slug, :string, size: 63
    end

    alter table(:site_addresses) do
      add :legacy_alias, :boolean, null: false, default: false
    end
  end

  defp add_booking_seats do
    alter table(:bookings) do
      add :seats, :integer, default: 1, null: false
    end

    alter table(:class_sessions) do
      add :public_booking_mode, :string, default: "online", null: false
    end

    create constraint(:class_sessions, :class_sessions_public_booking_mode,
             check: "public_booking_mode IN ('online', 'phone', 'hidden')"
           )

    create constraint(:bookings, :bookings_valid_seats,
             check: "seats > 0 AND (session_id IS NOT NULL OR seats = 1)"
           )
  end

  defp create_booking_funnel do
    create table(:booking_funnel_events, primary_key: false) do
      add :form_id, references(:publications, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :version_id, references(:publication_versions, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :journey, :uuid, null: false, primary_key: true
      add :step, :string, null: false, primary_key: true
      add :source, :string, null: false
      add :link_key, :string, null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:booking_funnel_events, [:form_id, :inserted_at])
  end

  defp add_booking_editor_fields do
    alter table(:bookings) do
      add :editor_fields, :map, null: false, default: %{}
    end

    create table(:booking_categories) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :name, :string, null: false
    end

    create unique_index(:booking_categories, [:organization_id, :name])
  end

  defp create_booking_reservations do
    create table(:booking_reservations) do
      add :organization_id, references(:organizations), null: false

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :parent_booking_id, references(:bookings, with: [organization_id: :organization_id]),
        null: false

      add :occupancy_id,
          references(:performer_occupancies, with: [organization_id: :organization_id]),
          null: false

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        null: false

      add :performer_id,
          references(:performer_branches,
            column: :performer_id,
            with: [organization_id: :organization_id, branch_id: :branch_id]
          ),
          null: false

      add :starts_at, :utc_datetime_usec, null: false
      add :ends_at, :utc_datetime_usec, null: false
      add :buffer_after_minutes, :integer, null: false
      add :cancelled_at, :utc_datetime_usec
      add :converted_booking_id, references(:bookings, with: [organization_id: :organization_id])
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:booking_reservations, [:occupancy_id])

    create index(:booking_reservations, [:branch_id, :starts_at],
             where: "cancelled_at IS NULL AND converted_booking_id IS NULL"
           )
  end
end
