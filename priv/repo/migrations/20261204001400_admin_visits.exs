defmodule Ritmica.Repo.Migrations.AdminVisits do
  use Ecto.Migration

  def change do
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
end
