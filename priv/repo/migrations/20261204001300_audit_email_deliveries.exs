defmodule Ritmica.Repo.Migrations.AuditEmailDeliveries do
  use Ecto.Migration

  def change do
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
end
