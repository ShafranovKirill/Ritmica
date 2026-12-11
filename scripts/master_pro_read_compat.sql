-- psql -X -v previous_reader=on -f scripts/master_pro_read_compat.sql
-- Set previous_reader=off to restore the actual studio version.
\set ON_ERROR_STOP on
\if :{?previous_reader}
\else
  \echo 'Set previous_reader to on or off.'
  \quit
\endif
BEGIN;
SELECT pg_advisory_xact_lock(17383,1);
LOCK TABLE platform.organization_routes IN SHARE ROW EXCLUSIVE MODE;
\if :previous_reader
CREATE OR REPLACE FUNCTION platform.advertise_v4_reader() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  IF NEW.schema_version IN (5,6,7,8) THEN NEW.schema_version:=4; END IF;
  RETURN NEW;
END $$;
-- PostgreSQL executes BEFORE triggers alphabetically, after upgrade_on_provision.
CREATE OR REPLACE TRIGGER z_advertise_v4 BEFORE INSERT OR UPDATE OF schema_version
  ON platform.organization_routes FOR EACH ROW EXECUTE FUNCTION platform.advertise_v4_reader();
UPDATE platform.organization_routes SET schema_version=4 WHERE schema_version IN (5,6,7,8);
\else
DROP TRIGGER IF EXISTS z_advertise_v4 ON platform.organization_routes;
DROP FUNCTION IF EXISTS platform.advertise_v4_reader();
DO $$
DECLARE r record; applied integer;
BEGIN
  FOR r IN SELECT organization_id FROM platform.organization_routes WHERE schema_version=4 LOOP
    EXECUTE format('SELECT max(version) FROM %I.schema_migrations',
                   'org_' || r.organization_id) INTO applied;
    IF applied IN (5,6,7,8) THEN
      UPDATE platform.organization_routes SET schema_version=applied WHERE organization_id=r.organization_id;
    END IF;
  END LOOP;
END $$;
\endif
COMMIT;
