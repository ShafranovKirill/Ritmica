defmodule Ritmica.Repo.Migrations.PaymentsAndVisits do
  use Ecto.Migration

  def change do
    create_payments()
    admin_visits()
    group_cancellations()
    create_benefit_types()
    add_analytics_evidence()
    encrypt_store_credentials()
  end

  defp create_payments do
    alter table(:bookings) do
      add :payment_hold, :boolean, null: false, default: false
    end

    create constraint(:bookings, :payment_hold_status,
             check: "NOT payment_hold OR status = 'confirmed'"
           )

    alter table(:memberships) do
      add :refund_payments, :boolean, null: false, default: false
    end

    create table(:payment_stores) do
      add :webhook_token, :uuid, null: false
      add :organization_id, references(:organizations), null: false
      add :provider, :string, null: false
      add :account_ref, :string, null: false
      add :secret_ref, :text, null: false
      add :mode, :string, null: false
      add :active, :boolean, null: false
      add :receipt_settings, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:payment_stores, [:organization_id, :id])
    create unique_index(:payment_stores, [:webhook_token])
    create unique_index(:payment_stores, [:provider, :account_ref, :mode])
    create constraint(:payment_stores, :payment_stores_shape, check: "mode IN ('test', 'live')")

    create table(:payment_policies) do
      add :organization_id, references(:organizations), null: false

      add :service_id, references(:services, with: [organization_id: :organization_id]),
        null: false

      add :store_id, references(:payment_stores, with: [organization_id: :organization_id]),
        null: false

      add :late_refund_percent, :bigint, null: false
      add :no_show_refund_percent, :bigint, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:payment_policies, [:organization_id, :service_id])

    create table(:payment_attempts) do
      add :dispatched_at, :utc_datetime_usec
      add :organization_id, references(:organizations), null: false
      add :store_id, references(:payment_stores, with: [organization_id: :organization_id])

      add :customer_id, references(:customers, with: [organization_id: :organization_id]),
        null: false

      add :actor_id, references(:accounts)
      add :reference, :uuid, null: false
      add :status, :string, null: false
      add :kind, :string, null: false
      add :amount_minor, :bigint, null: false
      add :currency, :string, null: false
      add :external_id, :string
      add :checkout_url, :text
      add :expires_at, :utc_datetime_usec
      add :release_at, :utc_datetime_usec
      add :released_at, :utc_datetime_usec
      add :return_url, :string
      add :package_terms, :map
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:payment_attempts, [:organization_id, :id])
    create unique_index(:payment_attempts, [:reference])
    create unique_index(:payment_attempts, [:store_id, :external_id])

    create constraint(:payment_attempts, :payment_attempts_shape,
             check:
               "status IN ('pending', 'succeeded', 'canceled', 'review') AND kind IN ('reserve', 'link', 'cash', 'package') AND amount_minor > 0"
           )

    create table(:payment_shares) do
      add :organization_id, references(:organizations), null: false

      add :attempt_id, references(:payment_attempts, with: [organization_id: :organization_id]),
        null: false

      add :booking_id, references(:bookings, with: [organization_id: :organization_id]),
        null: false

      add :amount_minor, :bigint, null: false
      add :policy, :map, null: false
      add :active, :boolean, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:payment_shares, [:organization_id, :id])
    create unique_index(:payment_shares, [:attempt_id, :booking_id])
    create index(:payment_shares, [:organization_id, :booking_id])
    create constraint(:payment_shares, :payment_shares_shape, check: "amount_minor >= 0")

    create table(:payment_refunds) do
      add :dispatched_at, :utc_datetime_usec
      add :organization_id, references(:organizations), null: false

      add :attempt_id, references(:payment_attempts, with: [organization_id: :organization_id]),
        null: false

      add :share_id, references(:payment_shares, with: [organization_id: :organization_id])
      add :actor_id, references(:accounts)
      add :reference, :uuid, null: false
      add :status, :string, null: false
      add :amount_minor, :bigint, null: false
      add :external_id, :string
      add :operation, :string, null: false
      add :reason, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:payment_refunds, [:organization_id, :id])
    create unique_index(:payment_refunds, [:reference])
    create unique_index(:payment_refunds, [:attempt_id, :external_id])
    create unique_index(:payment_refunds, [:attempt_id, :operation])

    create constraint(:payment_refunds, :payment_refunds_shape,
             check:
               "status IN ('pending', 'succeeded', 'canceled', 'review') AND amount_minor > 0"
           )

    create table(:payment_decisions) do
      add :organization_id, references(:organizations), null: false

      add :share_id, references(:payment_shares, with: [organization_id: :organization_id]),
        null: false

      add :booking_id, references(:bookings, with: [organization_id: :organization_id]),
        null: false

      add :actor_id, references(:accounts)
      add :initiative, :string, null: false
      add :status, :string, null: false
      add :suggested_minor, :bigint, null: false
      add :approved_minor, :bigint
      add :reason, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:payment_decisions, [:organization_id, :id])
    create unique_index(:payment_decisions, [:share_id])

    create constraint(:payment_decisions, :payment_decisions_shape,
             check:
               "initiative IN ('studio', 'customer', 'no_show') AND status IN ('automatic', 'review', 'approved') AND suggested_minor >= 0 AND approved_minor >= 0"
           )

    create table(:payment_receipts) do
      add :dispatched_at, :utc_datetime_usec
      add :organization_id, references(:organizations), null: false

      add :attempt_id, references(:payment_attempts, with: [organization_id: :organization_id]),
        null: false

      add :refund_id, references(:payment_refunds, with: [organization_id: :organization_id])
      add :share_id, references(:payment_shares, with: [organization_id: :organization_id])
      add :reference, :uuid, null: false
      add :kind, :string, null: false
      add :status, :string, null: false
      add :external_id, :string
      add :amount_minor, :bigint, null: false
      add :payload, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:payment_receipts, [:organization_id, :id])
    create unique_index(:payment_receipts, [:reference])
    create unique_index(:payment_receipts, [:organization_id, :external_id])

    create constraint(:payment_receipts, :payment_receipts_shape,
             check:
               "kind IN ('advance', 'settlement', 'refund') AND status IN ('pending', 'succeeded', 'canceled', 'review') AND amount_minor > 0"
           )

    create table(:cash_entries) do
      add :organization_id, references(:organizations), null: false

      add :attempt_id, references(:payment_attempts, with: [organization_id: :organization_id]),
        null: false

      add :refund_id, references(:payment_refunds, with: [organization_id: :organization_id])
      add :actor_id, references(:accounts)
      add :kind, :string, null: false
      add :amount_minor, :bigint, null: false
      add :currency, :string, null: false
      add :reference, :uuid, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:cash_entries, [:reference])
    create index(:cash_entries, [:organization_id, :id])

    create constraint(:cash_entries, :cash_entries_shape,
             check: "kind IN ('charge', 'refund') AND amount_minor > 0"
           )

    create table(:payment_inbox) do
      add :organization_id, references(:organizations), null: false

      add :store_id, references(:payment_stores, with: [organization_id: :organization_id]),
        null: false

      add :kind, :string, null: false
      add :external_id, :string, null: false
      add :event, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:payment_inbox, [:store_id, :event, :external_id])

    create constraint(:payment_inbox, :payment_inbox_shape,
             check: "kind IN ('payment', 'refund')"
           )

    create table(:visit_passes) do
      add :organization_id, references(:organizations), null: false

      add :customer_id, references(:customers, with: [organization_id: :organization_id]),
        null: false

      add :actor_id, references(:accounts)
      add :attempt_id, references(:payment_attempts, with: [organization_id: :organization_id])
      add :service_id, references(:services, with: [organization_id: :organization_id])
      add :total, :bigint, null: false
      add :available, :bigint, null: false
      add :expires_at, :utc_datetime_usec
      add :late_restore, :boolean, null: false
      add :no_show_restore, :boolean, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:visit_passes, [:organization_id, :id])
    create unique_index(:visit_passes, [:attempt_id])
    create constraint(:visit_passes, :visit_passes_shape, check: "total > 0 AND available >= 0")

    create table(:pass_visits) do
      add :organization_id, references(:organizations), null: false

      add :pass_id, references(:visit_passes, with: [organization_id: :organization_id]),
        null: false

      add :booking_id, references(:bookings, with: [organization_id: :organization_id]),
        null: false

      add :status, :string, null: false
      add :policy, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:pass_visits, [:organization_id, :id])
    create unique_index(:pass_visits, [:booking_id])

    create constraint(:pass_visits, :pass_visits_shape,
             check: "status IN ('reserved', 'spent', 'restored')"
           )

    create table(:pass_entries) do
      add :organization_id, references(:organizations), null: false

      add :pass_id, references(:visit_passes, with: [organization_id: :organization_id]),
        null: false

      add :booking_id, references(:bookings, with: [organization_id: :organization_id])
      add :actor_id, references(:accounts)
      add :operation, :string, null: false
      add :delta, :bigint, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:pass_entries, [:pass_id, :operation])

    create table(:gift_certificates) do
      add :organization_id, references(:organizations), null: false

      add :customer_id, references(:customers, with: [organization_id: :organization_id]),
        null: false

      add :actor_id, references(:accounts), null: false

      add :account_branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :nominal_minor, :bigint, null: false
      add :available_minor, :bigint, null: false
      add :currency, :string, null: false
      add :policy, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:gift_certificates, [:organization_id, :id])

    create constraint(:gift_certificates, :gift_certificates_shape,
             check: "nominal_minor > 0 AND available_minor >= 0"
           )

    create table(:certificate_entries) do
      add :organization_id, references(:organizations), null: false

      add :certificate_id,
          references(:gift_certificates, with: [organization_id: :organization_id]), null: false

      add :booking_id, references(:bookings, with: [organization_id: :organization_id])
      add :actor_id, references(:accounts), null: false
      add :operation, :string, null: false
      add :delta_minor, :bigint, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:certificate_entries, [:certificate_id, :operation])

    create table(:shift_cancellations) do
      add :organization_id, references(:organizations), null: false

      add :branch_id, references(:branches, with: [organization_id: :organization_id]),
        null: false

      add :performer_id, references(:performers, with: [organization_id: :organization_id]),
        null: false

      add :actor_id, references(:accounts), null: false
      add :day, :date, null: false
      add :digest, :string, null: false
      add :summary, :map, null: false
      add :status, :string, null: false
      add :expires_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:shift_cancellations, [:organization_id, :id])

    create constraint(:shift_cancellations, :shift_cancellations_shape,
             check: "status IN ('preview', 'running', 'done')"
           )

    create table(:shift_cancellation_items) do
      add :organization_id, references(:organizations), null: false

      add :cancellation_id,
          references(:shift_cancellations, with: [organization_id: :organization_id]), null: false

      add :booking_id, references(:bookings, with: [organization_id: :organization_id])
      add :session_id, references(:class_sessions, with: [organization_id: :organization_id])

      add :status, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:shift_cancellation_items, [:cancellation_id, :booking_id])

    create constraint(:shift_cancellation_items, :shift_cancellation_items_shape,
             check: "status IN ('pending', 'done')"
           )

    create unique_index(:shift_cancellation_items, [:cancellation_id, :session_id])
    create index(:shift_cancellation_items, [:session_id])

    create constraint(:shift_cancellation_items, :shift_item_target,
             check: "num_nonnulls(booking_id, session_id) = 1"
           )

    create unique_index(:payment_shares, [:booking_id], where: "active")
    create index(:payment_attempts, [:status, :id], where: "status IN ('pending', 'review')")

    create constraint(:payment_policies, :payment_refund_percentages,
             check:
               "late_refund_percent BETWEEN 0 AND 100 AND no_show_refund_percent BETWEEN 0 AND 100"
           )

    create constraint(:visit_passes, :pass_balance, check: "available <= total")

    create constraint(:gift_certificates, :certificate_balance,
             check: "available_minor <= nominal_minor"
           )
  end

  defp admin_visits do
    alter table(:bookings) do
      add :revision, :bigint, default: 1, null: false
      add :attendance, :string, default: "waiting", null: false
      add :attendance_actor_id, references(:accounts)
      add :attendance_changed_at, :utc_datetime_usec
    end

    create constraint(:bookings, :valid_operational_attendance,
             check: "attendance IN ('waiting', 'acknowledged', 'arrived')"
           )

    execute(
      """
      CREATE FUNCTION ritmica_advance_booking_revision() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF ROW(NEW.status, NEW.payment_hold, NEW.comment, NEW.attendance,
               NEW.branch_id, NEW.performer_id, NEW.session_id, NEW.starts_at, NEW.ends_at)
           IS DISTINCT FROM
           ROW(OLD.status, OLD.payment_hold, OLD.comment, OLD.attendance,
               OLD.branch_id, OLD.performer_id, OLD.session_id, OLD.starts_at, OLD.ends_at)
        THEN
          NEW.revision := OLD.revision + 1;
        END IF;
        RETURN NEW;
      END;
      $$
      """,
      "DROP FUNCTION ritmica_advance_booking_revision()"
    )

    execute(
      """
      CREATE TRIGGER advance_booking_revision BEFORE UPDATE ON bookings
      FOR EACH ROW EXECUTE FUNCTION ritmica_advance_booking_revision()
      """,
      "DROP TRIGGER advance_booking_revision ON bookings"
    )
  end

  defp group_cancellations do
    alter table(:shift_cancellations) do
      add :session_id, references(:class_sessions, with: [organization_id: :organization_id])
      add :reason, :text
    end
  end

  defp create_benefit_types do
    create table(:benefit_types) do
      add :organization_id, references(:organizations), null: false
      add :kind, :text, null: false
      add :name, :text, null: false
      add :price_minor, :bigint
      add :nominal_minor, :bigint
      add :currency, :text, null: false
      add :terms, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:benefit_types, [:organization_id, :kind, :id])
  end

  defp add_analytics_evidence do
    alter table(:class_sessions) do
      add :attendance_closed_at, :utc_datetime_usec
      add :attendance_capacity, :integer
    end

    create constraint(:class_sessions, :class_sessions_attendance_snapshot,
             check:
               "(attendance_closed_at IS NULL AND attendance_capacity IS NULL) OR (attendance_closed_at IS NOT NULL AND attendance_capacity IS NOT NULL AND attendance_capacity > 0)"
           )

    alter table(:organizations) do
      add :renewal_tracking_since, :utc_datetime_usec,
        null: false,
        default: fragment("timezone('UTC', now())")
    end

    alter table(:visit_passes) do
      add :renewed_from_id, references(:visit_passes, with: [organization_id: :organization_id])
    end

    create index(:visit_passes, [:renewed_from_id])
  end

  defp encrypt_store_credentials do
    alter table(:payment_stores) do
      modify :secret_ref, :text, null: true, from: {:text, null: false}
      add :encrypted_key, :binary
    end

    create constraint(:payment_stores, :payment_store_credential,
             check: "num_nonnulls(secret_ref, encrypted_key) = 1"
           )
  end
end
