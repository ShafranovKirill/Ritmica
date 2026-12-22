-- $1 is a newly provisioned studio. Canonicalize only its schema name for tbls.
WITH tables AS (
  SELECT c.oid, (CASE WHEN n.nspname = $1 THEN 'org_1' ELSE n.nspname END)
         || '.' || c.relname AS tbl
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname IN ('platform','public',$1) AND c.relkind IN ('r','p')
), idx AS (
  SELECT i.*, c.relname, a.amname,
         substr(pg_get_indexdef(i.indexrelid), strpos(pg_get_indexdef(i.indexrelid),' USING ')) AS shape
    FROM pg_index i JOIN tables t ON i.indrelid=t.oid
    JOIN pg_class c ON c.oid=i.indexrelid JOIN pg_am a ON a.oid=c.relam
), fk AS (
  SELECT f.conrelid, f.conname
    FROM pg_constraint f JOIN tables t ON t.oid=f.conrelid
   WHERE f.contype='f' AND NOT EXISTS (
     SELECT FROM idx i WHERE i.indrelid=f.conrelid AND i.amname='btree'
       AND i.indisvalid AND i.indpred IS NULL AND i.indnkeyatts >= cardinality(f.conkey)
       AND i.indkey[0:cardinality(f.conkey)-1] @> f.conkey
   )
), pairs AS (
  SELECT i.indrelid, i.relname || ' / ' || j.relname AS pair,
         i.shape=j.shape AND i.indisunique=j.indisunique AND i.indisexclusion=j.indisexclusion
           AND i.relname < j.relname AS same,
         i.amname='btree' AND j.amname='btree' AND NOT i.indisunique
           AND i.indpred IS NULL AND j.indpred IS NULL
           AND i.indexprs IS NULL AND j.indexprs IS NULL
           AND i.indnatts=i.indnkeyatts AND i.indnkeyatts < j.indnkeyatts
           AND NOT EXISTS (
             SELECT FROM generate_series(0,i.indnkeyatts-1) k
              WHERE i.indkey[k]<>j.indkey[k] OR i.indclass[k]<>j.indclass[k]
                 OR i.indoption[k]<>j.indoption[k] OR i.indcollation[k]<>j.indcollation[k]
           ) AS shorter
    FROM idx i JOIN idx j ON i.indrelid=j.indrelid AND i.indexrelid<>j.indexrelid
)
SELECT t.tbl,
 (SELECT count(*) FROM pg_attribute WHERE attrelid=t.oid AND attnum>0 AND NOT attisdropped),
 (SELECT count(*) FROM idx WHERE indrelid=t.oid AND indisprimary),
 (SELECT count(*) FROM idx WHERE indrelid=t.oid),
 (SELECT count(*) FROM pg_constraint WHERE conrelid=t.oid AND contype='f'),
 (SELECT count(*) FROM pg_constraint WHERE conrelid=t.oid AND contype='c'),
 (SELECT count(*) FROM pg_trigger WHERE tgrelid=t.oid AND NOT tgisinternal),
 (SELECT count(*) FROM idx WHERE indrelid=t.oid AND NOT (indisvalid AND indisready AND indislive)),
 coalesce((SELECT string_agg(conname,';' ORDER BY conname) FROM pg_constraint WHERE conrelid=t.oid AND NOT convalidated),''),
 coalesce((SELECT string_agg(conname,';' ORDER BY conname) FROM fk WHERE conrelid=t.oid),''),
 coalesce((SELECT string_agg(pair,';' ORDER BY pair) FROM pairs WHERE indrelid=t.oid AND same),''),
 coalesce((SELECT string_agg(pair,';' ORDER BY pair) FROM pairs WHERE indrelid=t.oid AND shorter),'')
FROM tables t ORDER BY t.tbl COLLATE "C"
