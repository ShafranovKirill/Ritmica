WITH namespaces AS (
  SELECT oid, nspname FROM pg_namespace WHERE nspname IN ('public', 'platform')
),
relations AS (
  SELECT c.*, n.nspname
  FROM pg_class c JOIN namespaces n ON n.oid = c.relnamespace
  WHERE NOT EXISTS (
    SELECT FROM pg_depend d
    WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e'
  )
),
objects AS (
  SELECT 'relation' AS kind, nspname || '.' || relname AS name, relname::text AS relation,
         jsonb_build_array(relkind, relpersistence, relrowsecurity, relforcerowsecurity,
           CASE WHEN relkind IN ('v', 'm') THEN pg_get_viewdef(oid) END,
           CASE WHEN relkind = 'p' THEN pg_get_partkeydef(oid) END,
           (SELECT jsonb_agg(jsonb_build_array(a.attname, format_type(a.atttypid, a.atttypmod),
               a.attnotnull, a.attidentity, a.attgenerated, pg_get_expr(d.adbin, d.adrelid))
               ORDER BY a.attnum)
            FROM pg_attribute a LEFT JOIN pg_attrdef d
              ON d.adrelid = a.attrelid AND d.adnum = a.attnum
            WHERE a.attrelid = relations.oid AND a.attnum > 0 AND NOT a.attisdropped)) AS definition
  FROM relations WHERE relkind NOT IN ('i', 'I', 'S')
  UNION ALL
  SELECT 'sequence', r.nspname || '.' || r.relname, parent.relname,
         jsonb_build_array(s.seqtypid::regtype, s.seqstart, s.seqincrement, s.seqmin, s.seqmax,
                           s.seqcache, s.seqcycle, parent.relname, a.attname)
  FROM relations r JOIN pg_sequence s ON s.seqrelid = r.oid
  LEFT JOIN pg_depend d ON d.classid = 'pg_class'::regclass AND d.objid = r.oid
    AND d.refclassid = 'pg_class'::regclass AND d.deptype IN ('a', 'i')
  LEFT JOIN pg_class parent ON parent.oid = d.refobjid
  LEFT JOIN pg_attribute a ON a.attrelid = d.refobjid AND a.attnum = d.refobjsubid
  UNION ALL
  SELECT 'constraint', r.nspname || '.' || r.relname || '.' || c.conname, r.relname,
         jsonb_build_array(pg_get_constraintdef(c.oid), c.convalidated)
  FROM pg_constraint c JOIN relations r ON r.oid = c.conrelid
  UNION ALL
  SELECT 'index', r.nspname || '.' || r.relname, parent.relname,
         jsonb_build_array(pg_get_indexdef(r.oid), i.indisvalid, i.indisready)
  FROM relations r JOIN pg_index i ON i.indexrelid = r.oid JOIN relations parent ON parent.oid = i.indrelid
  UNION ALL
  SELECT 'trigger', r.nspname || '.' || r.relname || '.' || t.tgname, r.relname,
         jsonb_build_array(pg_get_triggerdef(t.oid), t.tgenabled)
  FROM pg_trigger t JOIN relations r ON r.oid = t.tgrelid WHERE NOT t.tgisinternal
  UNION ALL
  SELECT 'routine', n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')',
         NULL, jsonb_build_array(CASE WHEN p.prokind <> 'a' THEN pg_get_functiondef(p.oid) END)
  FROM pg_proc p JOIN namespaces n ON n.oid = p.pronamespace
  WHERE NOT EXISTS (
    SELECT FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e'
  )
  UNION ALL
  SELECT 'type', n.nspname || '.' || t.typname, NULL,
         jsonb_build_array(t.typtype, t.typbasetype::regtype,
           (SELECT jsonb_agg(e.enumlabel ORDER BY e.enumsortorder) FROM pg_enum e WHERE e.enumtypid = t.oid))
  FROM pg_type t JOIN namespaces n ON n.oid = t.typnamespace
  WHERE t.typrelid = 0 AND t.typcategory <> 'A'
    AND NOT EXISTS (
      SELECT FROM pg_depend d WHERE d.classid = 'pg_type'::regclass AND d.objid = t.oid AND d.deptype = 'e'
    )
  UNION ALL
  SELECT 'extension', e.extname, NULL, jsonb_build_array(n.nspname, e.extversion)
  FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
  UNION ALL
  SELECT 'policy', r.nspname || '.' || r.relname || '.' || p.polname, r.relname,
         jsonb_build_array(p.polcmd, p.polpermissive, p.polroles,
                           pg_get_expr(p.polqual, r.oid), pg_get_expr(p.polwithcheck, r.oid))
  FROM pg_policy p JOIN relations r ON r.oid = p.polrelid
)
SELECT kind, name, coalesce(relation, ''), md5(definition::text)
FROM objects ORDER BY kind COLLATE "C", name COLLATE "C"
