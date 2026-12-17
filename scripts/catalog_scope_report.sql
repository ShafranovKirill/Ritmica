-- Run with psql against a v15 or v16 database. No names or customer data.
\set ON_ERROR_STOP on
BEGIN READ ONLY;
SELECT format($query$
  SELECT %2$s AS org, c.id AS category, c.owner_branch_id, c.branch_ids,
         (to_jsonb(c)->>'unified')::boolean AS migrated,
         array_agg(ROW(b.id,coalesce(pref.visible,true)) ORDER BY b.id) AS branch_visibility
    FROM %1$I.service_categories c
    JOIN %1$I.branches b USING (organization_id)
    LEFT JOIN %1$I.branch_category_settings pref ON pref.category_id=c.id AND pref.branch_id=b.id
   GROUP BY c.id ORDER BY c.id;

  SELECT %2$s AS org, s.id AS service, s.category_id, s.owner_branch_id,
         (to_jsonb(s)->>'unified')::boolean AS migrated,
         s.price_min_minor, s.price_max_minor, s.duration_minutes,
         array_agg(DISTINCT ROW(b.id,a.active,a.visible)) AS assignments,
         count(o.id) AS offers,
         array_agg(DISTINCT ROW(b.id,o.price_minor,o.currency,coalesce(o.duration_minutes,s.duration_minutes),o.inherits_price,o.public))
           FILTER (WHERE o.id IS NOT NULL) AS terms,
         CASE WHEN s.owner_branch_id IS NOT NULL THEN 'local'
              WHEN count(DISTINCT o.price_minor)>1 OR s.price_max_minor IS NOT NULL
                OR bool_or(o.currency <> 'RUB' OR coalesce(o.duration_minutes,s.duration_minutes) <> s.duration_minutes
                  OR (s.price_min_minor <> 0 AND o.price_minor <> s.price_min_minor)) THEN 'review terms'
              WHEN c.owner_branch_id IS NOT NULL OR bool_or(a.active AND cardinality(c.branch_ids)>0 AND NOT b.id=ANY(c.branch_ids))
                THEN 'review category'
              ELSE 'shared, including new branches' END AS result
    FROM %1$I.services s
    JOIN %1$I.branches b USING (organization_id)
    LEFT JOIN %1$I.service_categories c ON c.id=s.category_id
    LEFT JOIN %1$I.service_branches a ON a.service_id=s.id AND a.branch_id=b.id
    LEFT JOIN %1$I.offerings o ON o.service_id=s.id AND o.branch_id=b.id
   GROUP BY s.id,c.id ORDER BY s.id;

  SELECT %2$s AS org, b.currency, count(*) AS visits, sum(b.price_minor) AS total_minor,
         count(*) FILTER (WHERE s.id IS NULL) AS missing_services
    FROM %1$I.bookings b LEFT JOIN %1$I.services s ON s.id=b.service_id GROUP BY b.currency;
$query$, 'org_' || organization_id, organization_id)
FROM platform.organization_routes WHERE schema_version >= 15 ORDER BY organization_id
\gexec
ROLLBACK;
