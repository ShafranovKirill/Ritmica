-- Только синтетика в одной сессии psql. Все изменения откатываются.
\set ON_ERROR_STOP on
BEGIN;
DO $$
BEGIN
  IF current_database() <> 'ritmica_test' THEN RAISE EXCEPTION 'Use ritmica_test'; END IF;
END $$;
SET LOCAL search_path = pg_temp, pg_catalog;
SET LOCAL statement_timeout = '45s';
SET LOCAL jit = off;
SELECT version();

CREATE TEMP TABLE r_people (org bigint, id bigint, PRIMARY KEY (org,id));
CREATE TEMP TABLE r_services (LIKE r_people INCLUDING ALL);
CREATE TEMP TABLE r_locations (LIKE r_people INCLUDING ALL);
INSERT INTO r_people SELECT 1,i FROM generate_series(1,20000) i;
INSERT INTO r_services SELECT * FROM r_people;
INSERT INTO r_locations SELECT 1,i FROM generate_series(1,200) i;

CREATE TEMP TABLE r_staff (
  org bigint, person bigint, loc bigint, active boolean NOT NULL,
  PRIMARY KEY (org,person,loc),
  FOREIGN KEY (org,person) REFERENCES r_people,
  FOREIGN KEY (org,loc) REFERENCES r_locations
);
CREATE TEMP TABLE r_catalog (
  org bigint, service bigint, loc bigint, active boolean NOT NULL, visible boolean NOT NULL,
  PRIMARY KEY (org,service,loc),
  FOREIGN KEY (org,service) REFERENCES r_services,
  FOREIGN KEY (org,loc) REFERENCES r_locations
);
-- Два типа в одной таблице. Полные UNIQUE позволяют ссылаться на назначение.
CREATE TEMP TABLE r_typed (
  org bigint NOT NULL, person bigint, service bigint, loc bigint NOT NULL,
  active boolean NOT NULL, visible boolean,
  CHECK (num_nonnulls(person,service)=1 AND (service IS NULL)=(visible IS NULL)),
  UNIQUE (org,person,loc), UNIQUE (org,service,loc),
  FOREIGN KEY (org,person) REFERENCES r_people,
  FOREIGN KEY (org,service) REFERENCES r_services,
  FOREIGN KEY (org,loc) REFERENCES r_locations
);
-- Упрощённая универсальная схема без FK на концы, id и временных меток.
CREATE TEMP TABLE r_edges (
  org bigint, src_type text, src bigint, kind text, dst_type text, dst bigint,
  active boolean NOT NULL, metadata jsonb NOT NULL,
  PRIMARY KEY (org,src_type,src,kind,dst_type,dst)
);
INSERT INTO r_staff SELECT 1,i,1+(i*7+j*31)%200,(i+j)%10<>0
FROM generate_series(1,20000) i CROSS JOIN generate_series(1,3) j;
INSERT INTO r_catalog SELECT *,person%5<>0 FROM r_staff;
INSERT INTO r_typed SELECT org,person,NULL,loc,active,NULL::boolean FROM r_staff
UNION ALL SELECT org,NULL,service,loc,active,visible FROM r_catalog;
INSERT INTO r_edges SELECT org,'performer',person,'assigned_to','location',loc,active,'{}'::jsonb FROM r_staff
UNION ALL SELECT org,'service',service,'available_at','location',loc,active,jsonb_build_object('visible',visible) FROM r_catalog;
CREATE TEMP TABLE r_indexed (LIKE r_staff INCLUDING ALL);
ALTER TABLE r_indexed ADD FOREIGN KEY (org,person) REFERENCES r_people;
ALTER TABLE r_indexed ADD FOREIGN KEY (org,loc) REFERENCES r_locations;
INSERT INTO r_indexed SELECT * FROM r_staff;
CREATE INDEX ON r_indexed(org,loc,person);
CREATE INDEX ON r_catalog(org,loc,service);
CREATE INDEX ON r_typed(org,loc,person) WHERE person IS NOT NULL;
CREATE INDEX ON r_typed(org,loc,service) WHERE service IS NOT NULL;
CREATE INDEX ON r_edges(org,dst_type,dst,kind,src_type,src);

-- Минимальная модель входящего FK из записи.
CREATE TEMP TABLE r_booking (
  org bigint NOT NULL, person bigint NOT NULL, loc bigint NOT NULL,
  FOREIGN KEY (org,person,loc) REFERENCES r_typed(org,person,loc)
);
DO $$
BEGIN
  INSERT INTO r_booking VALUES (1,1,39);
  INSERT INTO r_typed VALUES (1,NULL,1,1,true,true);
  BEGIN
    INSERT INTO r_booking VALUES (1,1,1);
    RAISE EXCEPTION 'A service cannot stand in for a performer';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
  DELETE FROM r_typed WHERE org=1 AND service=1 AND loc=1;
  BEGIN
    INSERT INTO r_typed VALUES (1,1,1,1,true,true);
    RAISE EXCEPTION 'Two subjects accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO r_typed VALUES (2,1,NULL,1,true,NULL);
    RAISE EXCEPTION 'Different company accepted';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
  BEGIN
    DELETE FROM r_typed WHERE org=1 AND person=1 AND loc=39;
    RAISE EXCEPTION 'Referenced assignment deleted';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
END $$;
ANALYZE r_staff;
ANALYZE r_indexed;
ANALYZE r_catalog;
ANALYZE r_typed;
ANALYZE r_edges;
CREATE TEMP VIEW r_choices AS
  SELECT 'separate' variant, person,loc FROM r_staff WHERE org=1 AND active
  UNION ALL SELECT 'indexed',person,loc FROM r_indexed WHERE org=1 AND active
  UNION ALL SELECT 'typed',person,loc FROM r_typed WHERE org=1 AND person IS NOT NULL AND active
  UNION ALL SELECT 'generic',src,dst FROM r_edges WHERE org=1 AND src_type='performer'
    AND kind='assigned_to' AND dst_type='location' AND active;
DO $$
BEGIN
  IF EXISTS (SELECT person,loc FROM r_choices GROUP BY person,loc
             HAVING count(*)<>4 OR count(DISTINCT variant)<>4)
    OR (SELECT count(*) FROM r_choices)<>216000 THEN RAISE EXCEPTION 'Different results'; END IF;
END $$;

CREATE TEMP TABLE r_runs (variant text, scenario text, ms numeric, rows_read int, plan text);
DO $$
DECLARE
  i int; j int; v text; q text; p jsonb; scenario text; condition text;
BEGIN
  FOR i IN 1..110 LOOP
    FOR j IN 0..3 LOOP
      v := (ARRAY['separate','typed','generic','indexed'])[1+(i+j)%4];
      FOR scenario,condition IN SELECT * FROM (VALUES
         ('one',format('person=%s',1+(i*137)%20000)),
         ('batch',format('person BETWEEN %s AND %s',1+(i*137)%19900,100+(i*137)%19900)),
         ('reverse',format('loc=%s',1+(i*17)%200))
      ) AS cases(label,expr) LOOP
        q := format('SELECT person,loc FROM r_choices WHERE variant=%L AND %s',v,condition);
        EXECUTE 'EXPLAIN (ANALYZE,BUFFERS,TIMING OFF,FORMAT JSON) '||q INTO p;
        IF i>10 THEN
          INSERT INTO r_runs VALUES (v,scenario,(p->0->>'Execution Time')::numeric,
            (p->0->'Plan'->>'Actual Rows')::int,coalesce(p->0->'Plan'->'Plans'->0->>'Node Type',p->0->'Plan'->>'Node Type'));
        END IF;
      END LOOP;
    END LOOP;
  END LOOP;
END $$;

SELECT variant,scenario,string_agg(DISTINCT plan,',') plans,min(rows_read),max(rows_read),count(*) samples,
  percentile_disc(0.5) WITHIN GROUP (ORDER BY ms) p50_ms,
  percentile_disc(0.95) WITHIN GROUP (ORDER BY ms) p95_ms
FROM r_runs GROUP BY 1,2 ORDER BY 2,1;
SELECT pg_total_relation_size('r_staff')+pg_total_relation_size('r_catalog') AS separate_bytes,
       pg_total_relation_size('r_indexed')+pg_total_relation_size('r_catalog') AS indexed_bytes,
       pg_total_relation_size('r_typed') AS typed_bytes,pg_total_relation_size('r_edges') AS generic_bytes;
ROLLBACK;
