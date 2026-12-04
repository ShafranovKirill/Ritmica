defmodule Ritmica.Repo.Migrations.EmailContacts do
  use Ecto.Migration

  def change do
    create table(:email_contact_drafts, primary_key: false) do
      add :flow_id, references(:client_flows, on_delete: :delete_all), primary_key: true
      add :organization_id, references(:organizations), null: false
      add :account_id, references(:accounts)
      add :customer_id, references(:customers, on_delete: :delete_all)
      add :choice, :string, null: false
      add :address, :string
      add :version, :uuid, null: false
    end

    create table(:customer_email_contacts, primary_key: false) do
      add :customer_id, references(:customers, on_delete: :delete_all), primary_key: true
      add :organization_id, references(:organizations), null: false
      add :choice, :string, null: false
      add :address, :string
      add :version, :uuid, null: false
      add :consent_version, :string, null: false
      add :enabled_at, :utc_datetime_usec
      add :revoked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    for table <- [:email_contact_drafts, :customer_email_contacts] do
      create constraint(table, :"#{table}_source",
               check:
                 "(choice = 'local' AND address IS NOT NULL) OR (choice IN ('account', 'disabled') AND address IS NULL)"
             )
    end
  end
end
