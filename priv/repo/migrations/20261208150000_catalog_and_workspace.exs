defmodule Ritmica.Repo.Migrations.CatalogAndWorkspace do
  use Ecto.Migration

  def up do
    add_service_english_name()
    add_workspace_assignments()
    order_service_categories()
    branch_catalog_ownership()
    create_promotions()
    add_service_photos()
    expand_service_settings()
    allow_services_without_category()
    add_branch_profile_fields()
    create_platform_integrations()
    create_undo_receipts()
    index_undo_expiration()
    create_branch_panel_preferences()
    create_dashboard_layouts()
    add_dashboard_widget_widths()
    create_branch_overview_layouts()
    add_branch_catalog_settings()
  end

  defp add_service_english_name do
    alter table(:services) do
      add :public_name_en, :string, size: 160
    end
  end

  defp add_workspace_assignments do
    alter table(:performer_branches) do
      add :active, :boolean, null: false, default: true
    end

    create table(:service_branches, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        primary_key: true

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        primary_key: true

      add :active, :boolean, null: false, default: true
    end

    create index(:service_branches, [:organization_id, :branch_id, :service_id])

    execute """
    INSERT INTO service_branches (organization_id, service_id, branch_id)
    SELECT DISTINCT organization_id, service_id, branch_id FROM offerings
    ON CONFLICT DO NOTHING
    """

    alter table(:audit_events) do
      add :branch_id, references(:branches, with: [organization_id: :organization_id])
    end
  end

  defp order_service_categories do
    alter table(:service_categories) do
      add :position, :integer
    end
  end

  defp branch_catalog_ownership do
    for table <- [:services, :service_categories, :benefit_types] do
      alter table(table) do
        add :owner_branch_id, references(:branches, with: [organization_id: :organization_id])
      end
    end

    for table <- [:service_categories, :benefit_types] do
      alter table(table) do
        add :branch_ids, {:array, :bigint}, null: false, default: []
      end
    end

    alter table(:visit_passes) do
      add :branch_ids, {:array, :bigint}
    end

    drop unique_index(:service_categories, [:organization_id, :name])

    create unique_index(:service_categories, [:organization_id, :name],
             where: "owner_branch_id IS NULL"
           )

    create unique_index(:service_categories, [:owner_branch_id, :name])
  end

  defp create_promotions do
    create table(:promotions) do
      add :organization_id, references(:organizations), null: false
      add :owner_branch_id, references(:branches, with: [organization_id: :organization_id])
      add :branch_ids, {:array, :bigint}, null: false, default: []
      add :name, :text, null: false
      add :percent, :integer, null: false
      add :active, :boolean, null: false, default: true
      timestamps(type: :utc_datetime_usec)
    end

    create index(:promotions, [:organization_id, :active])
  end

  defp add_service_photos do
    alter table(:services) do
      add :photo_data, :text
    end
  end

  defp expand_service_settings do
    alter table(:services) do
      add :public_name, :string, size: 160
      add :public_description_html, :text
      add :service_type, :string, null: false, default: "individual"
      add :capacity, :integer
      add :price_min_minor, :bigint, null: false, default: 0
      add :price_max_minor, :bigint
      add :trial_enabled, :boolean, null: false, default: false
      add :trial_price_minor, :bigint
      add :prepayment_required, :boolean, null: false, default: false
      add :pass_required, :boolean, null: false, default: false
      add :auto_redeem, :boolean, null: false, default: false
      add :receipt_name, :string, size: 160
      add :reminder_interval, :string, size: 4
    end

    alter table(:offerings) do
      add :inherits_price, :boolean, null: false, default: false
    end

    execute """
            UPDATE services s SET price_min_minor = prices.base
            FROM (SELECT service_id, min(price_minor) AS base FROM offerings WHERE currency = 'RUB' GROUP BY service_id) prices
            WHERE s.id = prices.service_id
            """,
            "SELECT 1"

    execute """
            UPDATE services SET prepayment_required = true
            WHERE id IN (SELECT service_id FROM payment_policies)
            """,
            "SELECT 1"

    create constraint(:services, :service_price_range,
             check:
               "price_min_minor >= 0 AND (price_max_minor IS NULL OR price_max_minor >= price_min_minor)"
           )

    create constraint(:services, :service_trial_price,
             check:
               "(trial_enabled AND trial_price_minor IS NOT NULL AND trial_price_minor >= 0) OR (NOT trial_enabled AND trial_price_minor IS NULL)"
           )

    create constraint(:services, :service_seating,
             check:
               "(service_type = 'group' AND capacity IS NOT NULL AND capacity > 0) OR (service_type = 'individual' AND capacity IS NULL)"
           )

    # Existing booking, publication and reporting queries all use the effective offering price.
    # An inherited price is kept in sync even for catalog writes outside the card editor.
    execute """
            CREATE FUNCTION ritmica_refresh_inherited_prices() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              UPDATE offerings SET price_minor = NEW.price_min_minor
              WHERE service_id = NEW.id AND inherits_price;
              RETURN NEW;
            END;
            $$
            """,
            "DROP FUNCTION ritmica_refresh_inherited_prices()"

    execute """
            CREATE TRIGGER ritmica_refresh_inherited_prices AFTER UPDATE OF price_min_minor ON services
            FOR EACH ROW WHEN (OLD.price_min_minor IS DISTINCT FROM NEW.price_min_minor)
            EXECUTE FUNCTION ritmica_refresh_inherited_prices()
            """,
            "DROP TRIGGER ritmica_refresh_inherited_prices ON services"
  end

  defp allow_services_without_category do
    execute(
      "ALTER TABLE services ALTER COLUMN category_id DROP NOT NULL",
      "ALTER TABLE services ALTER COLUMN category_id SET NOT NULL"
    )
  end

  defp add_branch_profile_fields do
    alter table(:branches) do
      add :phone, :string
      add :logo_data, :text
      add :description, :text
    end
  end

  defp create_platform_integrations do
    create table(:platform_integrations, primary_key: false) do
      add :provider, :string, primary_key: true
      add :payload, :binary, null: false
    end
  end

  defp create_undo_receipts do
    create table(:undo_receipts) do
      add :token_digest, :binary, null: false
      add :organization_id, references(:organizations), null: false
      add :actor_id, references(:accounts), null: false
      add :kind, :string, null: false
      add :subject_id, :bigint, null: false
      add :before, :map
      add :after, :map, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:undo_receipts, [:token_digest])
    create index(:undo_receipts, [:organization_id, :subject_id])
  end

  defp index_undo_expiration do
    create index(:undo_receipts, [:expires_at])
  end

  defp create_branch_panel_preferences do
    create table(:branch_panel_preferences, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :branch_id, references(:branches, on_delete: :delete_all), primary_key: true
      add :enabled, :boolean, null: false, default: false
      add :favorites, {:array, :string}, null: false
    end

    create index(:branch_panel_preferences, [:branch_id])
  end

  defp create_dashboard_layouts do
    create table(:dashboard_layouts, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :organization_id, references(:organizations, on_delete: :delete_all), primary_key: true
      add :widgets, {:array, :string}, null: false
      add :shortcuts, {:array, :string}, null: false
    end

    create index(:dashboard_layouts, [:organization_id])
  end

  defp add_dashboard_widget_widths do
    alter table(:dashboard_layouts) do
      add :compact_widgets, {:array, :string}, default: ["statuses", "shortcuts"], null: false
    end
  end

  defp create_branch_overview_layouts do
    create table(:branch_overview_layouts, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :organization_id, references(:organizations, on_delete: :delete_all), primary_key: true

      add :branch_id,
          references(:branches,
            with: [organization_id: :organization_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :widgets, {:array, :string}, null: false
    end

    create index(:branch_overview_layouts, [:organization_id, :branch_id])
  end

  defp add_branch_catalog_settings do
    alter table(:service_branches) do
      add :visible, :boolean, null: false, default: true
    end

    create table(:branch_category_settings, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true

      add :branch_id,
          references(:branches,
            with: [organization_id: :organization_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :category_id,
          references(:service_categories,
            with: [organization_id: :organization_id],
            on_delete: :delete_all
          ),
          primary_key: true

      add :position, :integer
      add :visible, :boolean, null: false, default: true
    end

    for table <- ~w(branch_category_settings service_branches) do
      execute(
        "CREATE TRIGGER public_catalog_revision AFTER INSERT OR UPDATE OR DELETE ON #{table} FOR EACH ROW EXECUTE FUNCTION bump_public_catalog_revision()",
        "DROP TRIGGER public_catalog_revision ON #{table}"
      )
    end
  end
end
