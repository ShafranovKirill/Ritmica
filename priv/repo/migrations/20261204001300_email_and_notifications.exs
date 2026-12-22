defmodule Ritmica.Repo.Migrations.EmailAndNotifications do
  use Ecto.Migration

  def up do
    system_email()
    visit_email()
    email_contacts()
    email_identity()
    audit_email_deliveries()
    visit_corrections()
    wait_invitation_delivery()
  end

  defp system_email do
    execute(
      "ALTER TABLE notification_deliveries ALTER COLUMN rule_id DROP NOT NULL, ALTER COLUMN event_id DROP NOT NULL",
      "ALTER TABLE notification_deliveries ALTER COLUMN rule_id SET NOT NULL, ALTER COLUMN event_id SET NOT NULL"
    )

    alter table(:notification_deliveries) do
      add :system_purpose, :string
      add :system_key, :string
      add :email_payload, :binary
      add :email_expires_at, :utc_datetime_usec
      add :email_guard, :map
      add :email_attempts, :integer, null: false, default: 0
      add :email_result, :string
      add :email_recipient, :string
      add :email_template_version, :string
      add :email_postbox_id, :string
    end

    create unique_index(:notification_deliveries, [:system_purpose, :system_key],
             where: "system_purpose IS NOT NULL"
           )

    create constraint(:notification_deliveries, :notification_delivery_source,
             check: """
             (rule_id IS NOT NULL AND event_id IS NOT NULL AND system_purpose IS NULL AND system_key IS NULL)
             OR
             (rule_id IS NULL AND event_id IS NULL AND system_purpose IS NOT NULL AND system_key IS NOT NULL)
             """
           )

    create table(:email_challenges, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :flow_id, references(:client_flows, on_delete: :delete_all), null: false
      add :organization_id, references(:organizations), null: false
      add :account_id, references(:accounts)
      add :purpose, :string, null: false
      add :address_key, :binary, null: false
      add :ip_key, :binary, null: false
      add :address_payload, :binary
      add :digest, :binary
      add :context, :map, null: false, default: %{}
      add :status, :string, null: false
      add :deliverable, :boolean, null: false
      add :tries, :integer, null: false, default: 0
      add :expires_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:email_challenges, [:address_key, :inserted_at])
    create index(:email_challenges, [:ip_key, :inserted_at])
    create index(:email_challenges, [:flow_id, :inserted_at])
    create index(:email_challenges, [:organization_id, :inserted_at])

    create table(:email_audit_events) do
      add :account_id, references(:accounts)
      add :organization_id, references(:organizations)
      add :operation_id, :uuid
      add :purpose, :string, null: false
      add :outcome, :string, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:email_audit_events, [:operation_id])

    create table(:email_challenge_failures) do
      add :address_key, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:email_challenge_failures, [:address_key, :inserted_at])
    create index(:email_challenge_failures, [:inserted_at])
  end

  defp visit_email do
    alter table(:booking_events) do
      add :refund_id, references(:payment_refunds)
      add :refund_amount_minor, :bigint
    end

    alter table(:notification_deliveries) do
      add :recipient_version, :string
    end

    create index(:booking_events, [:refund_id])

    create unique_index(:booking_events, [:refund_id, :booking_id, :kind],
             where: "refund_id IS NOT NULL"
           )
  end

  defp email_contacts do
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

  defp email_identity do
    alter table(:accounts) do
      add :client_session_version, :bigint, null: false, default: 0
    end

    alter table(:client_flows) do
      add :session_version, :bigint, null: false, default: 0
      add :authenticated_at, :utc_datetime_usec
      add :authentication_method, :string
    end

    create table(:client_email_credentials) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :address, :text, null: false
      add :normalized, :text, null: false
      add :version, :uuid, null: false
      add :verified_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:client_email_credentials, [:account_id], where: "revoked_at IS NULL")
    create unique_index(:client_email_credentials, [:normalized], where: "revoked_at IS NULL")

    create table(:client_email_changes, primary_key: false) do
      add :flow_id, references(:client_flows, on_delete: :delete_all), primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :credential_version, :uuid, null: false
      add :new_address, :text, null: false
      add :normalized, :text, null: false
      add :approved, :boolean, null: false, default: false
      add :expires_at, :utc_datetime_usec, null: false
      add :operation, :uuid, null: false
    end
  end

  defp audit_email_deliveries do
    create table(:email_delivery_transitions) do
      add :delivery_id, references(:notification_deliveries, on_delete: :nilify_all)
      add :status, :string, null: false
      add :reason, :string
      add :attempts, :integer, null: false
      add :smtp_reference, :string
      add :postbox_reference, :string
      add :occurred_at, :utc_datetime_usec, null: false
    end

    create index(:email_delivery_transitions, [:delivery_id, :id])

    execute(
      """
      CREATE FUNCTION audit_email_delivery_transition() RETURNS trigger AS $$
      BEGIN
        IF NEW.email_template_version IS NOT NULL AND
           (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM NEW.status) THEN
          INSERT INTO email_delivery_transitions
            (delivery_id, status, reason, attempts, smtp_reference, postbox_reference, occurred_at)
          VALUES (NEW.id, NEW.status, NEW.email_result, NEW.email_attempts,
            NEW.provider_id, NEW.email_postbox_id, timezone('UTC', now()));
        END IF;
        RETURN NEW;
      END;
      $$ LANGUAGE plpgsql
      """,
      "DROP FUNCTION audit_email_delivery_transition()"
    )

    execute(
      """
      CREATE TRIGGER email_delivery_transition
      AFTER INSERT OR UPDATE OF status ON notification_deliveries
      FOR EACH ROW EXECUTE FUNCTION audit_email_delivery_transition()
      """,
      "DROP TRIGGER email_delivery_transition ON notification_deliveries"
    )
  end

  defp visit_corrections do
    drop index(:bookings, [:session_id, :customer_id])

    create unique_index(:bookings, [:session_id, :customer_id],
             where: "status IN ('confirmed', 'completed')"
           )

    drop constraint(:payment_decisions, :payment_decisions_shape)

    create constraint(:payment_decisions, :payment_decisions_shape,
             check:
               "initiative IN ('studio', 'customer', 'no_show') AND status IN ('automatic', 'review', 'approved', 'superseded') AND suggested_minor >= 0 AND approved_minor >= 0"
           )

    alter table(:booking_events) do
      add :change, :map
    end
  end

  defp wait_invitation_delivery do
    alter table(:wait_invitations) do
      add :delivery_status, :string
      add :requested_at, :utc_datetime_usec
      add :recipient_digest, :binary
      add :recipient_hint, :string
      add :provider_id, :string
    end

    alter table(:notification_deliveries) do
      add :recipient_hint, :string
    end

    create index(:customers, [:organization_id, :branch_id, :id])
    create index(:bookings, [:organization_id, :customer_id, :id])
    create index(:booking_events, [:organization_id, :inserted_at, :id])
  end
end
