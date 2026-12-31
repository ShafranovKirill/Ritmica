defmodule Ritmica.Repo.Migrations.CampaignScenarios do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION platform.install_campaign_scenarios(studio text) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      EXECUTE format('ALTER TABLE %I.customers ADD COLUMN IF NOT EXISTS birth_date date', studio);
      EXECUTE format('ALTER TABLE %I.campaigns
        ADD COLUMN IF NOT EXISTS scenario text,
        ADD COLUMN IF NOT EXISTS rule_id bigint,
        ADD COLUMN IF NOT EXISTS run_on date,
        ADD COLUMN IF NOT EXISTS active boolean NOT NULL DEFAULT false,
        ADD COLUMN IF NOT EXISTS criteria jsonb', studio);
      EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS campaigns_active_scenario
        ON %I.campaigns (organization_id, scenario) WHERE active', studio);
      EXECUTE format('CREATE INDEX IF NOT EXISTS campaign_delivery_history
        ON %I.campaign_recipients (organization_id, customer_id, updated_at) WHERE status = ''delivered''', studio);
    END $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.install_campaign_scenarios(text) FROM PUBLIC")

    execute("""
    DO $$ DECLARE route record;
    BEGIN
      PERFORM platform.install_campaign_scenarios('public');
      FOR route IN SELECT organization_id FROM platform.organization_routes WHERE schema_version >= 1 FOR UPDATE LOOP
        PERFORM platform.install_campaign_scenarios('org_' || route.organization_id);
      END LOOP;
    END $$
    """)

    execute("""
    CREATE FUNCTION platform.ensure_campaign_scenarios() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      PERFORM platform.install_campaign_scenarios('org_' || NEW.organization_id);
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER ensure_campaign_scenarios AFTER UPDATE OF schema_version, source
    ON platform.organization_routes FOR EACH ROW WHEN (NEW.schema_version >= 1)
    EXECUTE FUNCTION platform.ensure_campaign_scenarios()
    """)
  end
end
