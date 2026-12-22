defmodule Ritmica.Repo.Migrations.CrmAndReporting do
  use Ecto.Migration

  def change do
    create_crm_and_reporting()
    add_campaign_skip_reason()
    create_payroll_rules()
    add_customer_contact_email()
  end

  defp create_crm_and_reporting do
    create table(:customer_categories) do
      add :organization_id, references(:organizations), null: false
      add :name, :string, null: false
    end

    create unique_index(:customer_categories, [:organization_id, :id])
    create unique_index(:customer_categories, [:organization_id, :name])

    alter table(:customers) do
      add :category_id, scoped(:customer_categories)
      add :stage, :string, null: false, default: "new"
    end

    create index(:customers, [:organization_id, :category_id, :stage])

    create table(:customer_segments) do
      add :organization_id, references(:organizations), null: false
      add :name, :string, null: false
      add :criteria, :map, null: false
    end

    create unique_index(:customer_segments, [:organization_id, :name])

    create table(:customer_discounts) do
      add :organization_id, references(:organizations), null: false
      add :customer_id, scoped(:customers), null: false
      add :service_id, scoped(:services), null: false
      add :name, :string, null: false
      add :priority, :integer, null: false
      add :combinable, :boolean, null: false
      add :percent, :integer, null: false
      add :revision, :integer, null: false
    end

    create unique_index(:customer_discounts, [:organization_id, :customer_id, :service_id, :name])
    create constraint(:customer_discounts, :discount_percent, check: "percent BETWEEN 0 AND 100")

    create table(:customer_bonus_entries) do
      add :organization_id, references(:organizations), null: false
      add :booking_id, scoped(:bookings), null: false
      add :customer_id, scoped(:customers), null: false
      add :actor_id, references(:accounts), null: false
      add :points, :integer, null: false
      add :reason, :string, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:customer_bonus_entries, [:organization_id, :booking_id])
    create index(:customer_bonus_entries, [:organization_id, :customer_id])

    create unique_index(:customer_segments, [:organization_id, :id])

    create table(:campaigns) do
      add :organization_id, references(:organizations), null: false
      add :request_key, :string, null: false
      add :segment_id, scoped(:customer_segments), null: false
      add :actor_id, references(:accounts), null: false
      add :channel, :string, null: false
      add :body, :text, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:campaigns, [:organization_id, :id])
    create unique_index(:campaigns, [:organization_id, :request_key])

    create table(:campaign_recipients) do
      add :organization_id, references(:organizations), null: false
      add :campaign_id, scoped(:campaigns), null: false
      add :customer_id, scoped(:customers), null: false
      add :status, :string, null: false
      add :provider_id, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:campaign_recipients, [:campaign_id, :customer_id])

    create table(:analytics_connections) do
      add :organization_id, references(:organizations), null: false
      add :counter_id, :bigint
      add :goals, :map, null: false
      add :direct_login, :string
      add :secret_ref, :string, null: false
      add :time_zone, :string, null: false
      add :currency, :string, null: false
      add :include_vat, :boolean, null: false
      add :model, :string, null: false
      add :active, :boolean, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:analytics_connections, [:organization_id, :id])
    create unique_index(:analytics_connections, [:organization_id], where: "active")

    alter table(:client_flows) do
      add :attribution, :map
    end

    create table(:booking_attributions, primary_key: false) do
      add :organization_id, references(:organizations), null: false
      add :booking_id, scoped(:bookings), primary_key: true
      add :origin_booking_id, scoped(:bookings), null: false
      add :connection_id, scoped(:analytics_connections), null: false
      add :campaign_ref, :bigint
      add :client_id, :string
      add :yclid, :string
      add :tags, :map, null: false
    end

    create index(:booking_attributions, [:organization_id, :origin_booking_id])
    create index(:booking_attributions, [:organization_id, :connection_id, :campaign_ref])

    create unique_index(:booking_events, [:organization_id, :id])

    create table(:analytics_deliveries) do
      add :organization_id, references(:organizations), null: false
      add :event_id, scoped(:booking_events), null: false
      add :connection_id, scoped(:analytics_connections), null: false
      add :status, :string, null: false
      add :upload_id, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:analytics_deliveries, [:event_id])

    create table(:direct_imports) do
      add :organization_id, references(:organizations), null: false
      add :connection_id, scoped(:analytics_connections), null: false
      add :starts_on, :date, null: false
      add :ends_on, :date, null: false
      add :status, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create table(:direct_costs) do
      add :organization_id, references(:organizations), null: false
      add :connection_id, scoped(:analytics_connections), null: false
      add :campaign_ref, :bigint, null: false
      add :campaign_name, :string
      add :day, :date, null: false
      add :amount_minor, :bigint, null: false
    end

    create unique_index(:direct_costs, [:connection_id, :day, :campaign_ref])
    create constraint(:direct_costs, :direct_amount, check: "amount_minor >= 0")

    create table(:payroll_statements) do
      add :organization_id, references(:organizations), null: false
      add :branch_id, scoped(:branches), null: false
      add :performer_id, scoped(:performers), null: false
      add :actor_id, references(:accounts), null: false
      add :starts_on, :date, null: false
      add :ends_on, :date, null: false
      add :revision, :integer, null: false
      add :rule_version, :integer, null: false
      add :base_minor, :bigint, null: false
      add :total_minor, :bigint, null: false
      add :currency, :string, null: false
      add :adjustments, :map, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(
             :payroll_statements,
             [:organization_id, :branch_id, :performer_id, :starts_on, :ends_on, :revision],
             name: :payroll_statement_revisions
           )

    create table(:data_exchange_files) do
      add :organization_id, references(:organizations), null: false
      add :branch_id, scoped(:branches), null: false
      add :actor_id, references(:accounts), null: false
      add :kind, :string, null: false
      add :operation, :string, null: false
      add :fingerprint, :binary
      add :content, :binary
      add :result, :map
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(
             :data_exchange_files,
             [:organization_id, :branch_id, :operation, :kind, :fingerprint],
             name: :data_exchange_import_keys
           )
  end

  defp scoped(table), do: references(table, with: [organization_id: :organization_id])

  defp add_campaign_skip_reason do
    alter table(:campaign_recipients) do
      add(:skip_reason, :text)
    end
  end

  defp create_payroll_rules do
    create table(:payroll_rules) do
      add :organization_id, references(:organizations), null: false
      add :name, :string, null: false
      add :starts_on, :date, null: false
      add :ends_on, :date
      add :description, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:payroll_rules, [:organization_id, :name, :starts_on],
             name: :payroll_rule_identity
           )

    create constraint(:payroll_rules, :payroll_rule_dates, check: "ends_on >= starts_on")
  end

  defp add_customer_contact_email do
    alter table(:customers) do
      add :contact_email, :string
    end
  end
end
