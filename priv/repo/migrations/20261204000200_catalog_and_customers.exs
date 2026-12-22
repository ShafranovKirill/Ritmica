defmodule Ritmica.Repo.Migrations.CatalogAndCustomers do
  use Ecto.Migration

  def change do
    create_catalog_and_customers()
    invited_performer()
    staff_profiles()
  end

  defp create_catalog_and_customers do
    create table(:performers) do
      add :organization_id, references(:organizations), null: false
      add :account_id, references(:accounts)
      add :name, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:performers, [:organization_id, :id])
    create unique_index(:performers, [:organization_id, :account_id])

    create table(:performer_branches, primary_key: false) do
      add :organization_id, references(:organizations), primary_key: true

      add :performer_id, references(:performers, with: [organization_id: :organization_id]),
        primary_key: true

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        primary_key: true
    end

    create table(:service_categories) do
      add :organization_id, references(:organizations), null: false
      add :name, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:service_categories, [:organization_id, :id])
    create unique_index(:service_categories, [:organization_id, :name])

    create table(:services) do
      add :organization_id, references(:organizations), null: false

      add :category_id,
          references(:service_categories, with: [organization_id: :organization_id]), null: false

      add :name, :string, null: false
      add :duration_minutes, :integer, null: false
      add :buffer_before_minutes, :integer, null: false, default: 0
      add :buffer_after_minutes, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:services, [:organization_id, :id])
    create index(:services, [:organization_id, :category_id])

    create constraint(:services, :service_duration,
             check:
               "duration_minutes > 0 AND buffer_before_minutes >= 0 AND buffer_after_minutes >= 0"
           )

    create table(:offerings) do
      add :organization_id, references(:organizations), null: false

      add :performer_id,
          references(:performer_branches,
            column: :performer_id,
            with: [organization_id: :organization_id, branch_id: :branch_id]
          ),
          null: false

      add :branch_id, :bigint, null: false

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        null: false

      add :price_minor, :bigint, null: false
      add :currency, :string, null: false, default: "RUB"
      add :public, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:offerings, [:organization_id, :branch_id, :performer_id, :service_id],
             name: :offerings_local_price_index
           )

    create constraint(:offerings, :offering_price,
             check: "price_minor >= 0 AND currency ~ '^[A-Z]{3}$'"
           )

    create table(:customers) do
      add :organization_id, references(:organizations), null: false

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :performer_id,
          references(:performer_branches,
            column: :performer_id,
            with: [organization_id: :organization_id, branch_id: :branch_id]
          )

      add :account_id, references(:accounts)
      add :name, :string, null: false
      add :phone, :string, null: false
      add :phone_source, :string, null: false, default: "manual"
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:customers, [:organization_id, :id])
    create unique_index(:customers, [:organization_id, :account_id])
    create index(:customers, [:organization_id, :phone])
    create index(:customers, [:organization_id, :branch_id])

    create constraint(:customers, :customer_phone,
             check: "phone ~ '^[+][1-9][0-9]{7,14}$' AND phone_source IN ('manual', 'verified')"
           )

    create table(:customer_consents) do
      add :organization_id, references(:organizations), null: false

      add :customer_id, references(:customers, with: [organization_id: :organization_id]),
        null: false

      add :actor_id, references(:accounts), null: false
      add :purpose, :string, null: false
      add :policy_version, :string, null: false
      add :granted, :boolean, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:customer_consents, [:organization_id, :customer_id, :purpose, :id])

    create table(:notes) do
      add :organization_id, references(:organizations), null: false
      add :branch_id, references(:branches, with: [organization_id: :organization_id])
      add :performer_id, references(:performers, with: [organization_id: :organization_id])
      add :service_id, references(:services, with: [organization_id: :organization_id])
      add :customer_id, references(:customers, with: [organization_id: :organization_id])
      add :author_id, references(:accounts), null: false
      add :body, :text, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create constraint(:notes, :one_note_subject,
             check: "num_nonnulls(branch_id, performer_id, service_id, customer_id) = 1"
           )

    for subject <- [:branch_id, :performer_id, :service_id, :customer_id] do
      create index(:notes, [:organization_id, subject, :id])
    end
  end

  defp invited_performer do
    alter table(:invitations) do
      add :performer_id, references(:performers, with: [organization_id: :organization_id])
    end
  end

  defp staff_profiles do
    alter table(:performers) do
      add :position, :string
      add :specialization, :string
      add :photo_data, :text
      add :dismissed, :boolean, null: false, default: false
      add :archived, :boolean, null: false, default: false
    end
  end
end
