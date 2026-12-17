-- Run with psql on ritmica_test after platform migrations. No application rows are used.
\set ON_ERROR_STOP on
BEGIN;
DO $$
BEGIN
  IF current_database() <> 'ritmica_test' THEN
    RAISE EXCEPTION 'ritmica_test required';
  END IF;
END $$;
CREATE SCHEMA org_9141700;
SET LOCAL search_path TO org_9141700;
CREATE TABLE schema_migrations(version bigint PRIMARY KEY, inserted_at timestamp);
CREATE TABLE branches(organization_id bigint, id bigint PRIMARY KEY);
CREATE TABLE promotions(organization_id bigint,id bigint PRIMARY KEY,owner_branch_id bigint,branch_ids bigint[]);
CREATE TABLE benefit_types(LIKE promotions INCLUDING ALL);
INSERT INTO branches VALUES (9141700,1),(9141700,2);
INSERT INTO promotions VALUES
  (9141700,1,NULL,ARRAY[1]),(9141700,2,2,ARRAY[2]),
  (9141700,3,NULL,ARRAY[]::bigint[]),(9141700,4,NULL,ARRAY[42]);
INSERT INTO benefit_types SELECT * FROM promotions;
SAVEPOINT before_upgrade;
SELECT platform.apply_studio_v17(9141700);
ROLLBACK TO before_upgrade;
DO $$
BEGIN
  IF EXISTS(SELECT FROM schema_migrations) OR EXISTS(
    SELECT FROM information_schema.columns WHERE table_schema='org_9141700' AND column_name='disabled_branch_ids'
  ) THEN RAISE EXCEPTION 'rollback failed'; END IF;
END $$;
SELECT platform.apply_studio_v17(9141700);
INSERT INTO branches VALUES (9141700,3);
DO $$
BEGIN
  IF (SELECT count(*) FROM schema_migrations WHERE version=17) <> 1 OR
     (SELECT count(*) FROM (
       SELECT * FROM promotions UNION ALL SELECT * FROM benefit_types
     ) t WHERE
       (id=1 AND branch_ids=ARRAY[1]::bigint[] AND disabled_branch_ids=ARRAY[2]::bigint[]) OR
       (id=2 AND owner_branch_id=2 AND disabled_branch_ids IS NULL) OR
       (id=3 AND disabled_branch_ids=ARRAY[]::bigint[]) OR
       (id=4 AND branch_ids=ARRAY[42]::bigint[] AND disabled_branch_ids IS NULL)
     ) <> 8 THEN RAISE EXCEPTION 'unexpected loyalty scope'; END IF;
END $$;
ROLLBACK;
