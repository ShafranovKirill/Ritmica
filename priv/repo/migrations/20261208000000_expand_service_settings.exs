defmodule Ritmica.Repo.Migrations.ExpandServiceSettings do
  use Ecto.Migration

  def change do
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
end
