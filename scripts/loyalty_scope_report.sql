\set ON_ERROR_STOP on
BEGIN READ ONLY;
SELECT format($query$
 SELECT %2$s AS org,
 (SELECT array_agg(id ORDER BY id) FROM %1$I.branches) branches,
 (SELECT count(*) FROM %1$I.bookings) visits,
 (SELECT sum(price_minor) FROM %1$I.bookings) amount,
 (SELECT sum(available_minor) FROM %1$I.gift_certificates) gifts,
 (SELECT sum(available) FROM %1$I.visit_passes) passes,
 (SELECT count(*) FROM %1$I.visit_passes p LEFT JOIN %1$I.benefit_types t ON t.id=p.benefit_type_id
 WHERE p.benefit_type_id IS NOT NULL AND t.id IS NULL) missing;
 SELECT %2$s AS org, count(*) links, count(*) FILTER(WHERE t.id IS NULL OR s.id IS NULL) broken
   FROM %1$I.service_pass_types l
   LEFT JOIN %1$I.benefit_types t ON t.id=l.benefit_type_id
   LEFT JOIN %1$I.services s ON s.id=l.service_id;
 SELECT %2$s AS org,
   (SELECT count(*) FROM %1$I.gift_certificates c WHERE c.available_minor IS DISTINCT FROM
     (SELECT sum(delta_minor) FROM %1$I.certificate_entries WHERE certificate_id=c.id)) gift_mismatch,
   (SELECT count(*) FROM %1$I.visit_passes p WHERE p.available IS DISTINCT FROM
     (SELECT sum(delta) FROM %1$I.pass_entries WHERE pass_id=p.id)) pass_mismatch;
 WITH items AS (
 SELECT kind,id,owner_branch_id,branch_ids,to_jsonb(t)->'disabled_branch_ids' disabled FROM %1$I.benefit_types t
 UNION ALL SELECT 'promotion',id,owner_branch_id,branch_ids,to_jsonb(p)->'disabled_branch_ids' FROM %1$I.promotions p)
 SELECT %2$s AS org, items.*,
   ARRAY(SELECT id FROM %1$I.branches b WHERE items.owner_branch_id IS NULL
          AND cardinality(items.branch_ids)>0 AND NOT b.id=ANY(items.branch_ids) ORDER BY id) expected_at_transition,
   ARRAY(SELECT x FROM unnest(items.branch_ids) AS x WHERE NOT EXISTS
     (SELECT FROM %1$I.branches b WHERE b.id=x)) unknown_branches
 FROM items ORDER BY kind,id;
 SELECT md5(string_agg(row(id,policy,nominal_minor,available_minor,currency)::text,',' ORDER BY id)) certificates FROM %1$I.gift_certificates;
 SELECT md5(string_agg(row(id,total,available,service_id,branch_ids,benefit_type_id,expires_at,late_restore,no_show_restore)::text,',' ORDER BY id)) passes FROM %1$I.visit_passes;
$query$, 'org_' || organization_id, organization_id)
FROM platform.organization_routes WHERE schema_version >= 16 ORDER BY organization_id
\gexec
ROLLBACK;
