-- Only synthetic rows in this connection. The first 30000 rows are hidden.
CREATE TEMP TABLE edges (source bigint, target bigint, visible boolean, PRIMARY KEY(source,target));
INSERT INTO edges
SELECT s,t,t > CASE WHEN s=1 THEN 30000 ELSE 2 END
FROM generate_series(1,100) s
CROSS JOIN LATERAL generate_series(1,CASE WHEN s=1 THEN 50000 WHEN s%7=0 THEN 2 ELSE 35 END) t;
ANALYZE edges;
CREATE TEMP VIEW ranked AS
  SELECT source,target FROM (
    SELECT source,target,row_number() OVER (PARTITION BY source ORDER BY target) AS rn
    FROM edges WHERE visible AND source BETWEEN 1 AND :n
  ) r WHERE rn <= 21;
CREATE TEMP VIEW sought AS
  SELECT s AS source,e.target FROM generate_series(1,:n) s
  CROSS JOIN LATERAL (
    SELECT target FROM edges WHERE source=s AND visible ORDER BY target LIMIT 21
  ) e;
DO $$
BEGIN
 IF EXISTS ((TABLE ranked EXCEPT ALL TABLE sought) UNION ALL (TABLE sought EXCEPT ALL TABLE ranked))
 OR (SELECT min(target) FROM ranked WHERE source=1) <> 30001
 OR (SELECT count(*) FROM ranked WHERE source=1) <> 21
 OR EXISTS (SELECT FROM ranked WHERE source%7=0)
 THEN RAISE EXCEPTION 'batch mismatch'; END IF;
END $$;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM ranked ORDER BY source,target;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM sought ORDER BY source,target;
