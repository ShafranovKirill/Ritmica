\set ON_ERROR_STOP on
BEGIN READ ONLY;
SELECT format($q$
SELECT %2$s AS org, count(*) cards, count(DISTINCT coalesce((to_jsonb(c)->>'person_id')::bigint,id)) people,
 count(*) FILTER (WHERE phone IS NULL) no_phone,
 (SELECT count(*) FROM (SELECT phone FROM %1$I.customers x WHERE phone IS NOT NULL GROUP BY phone HAVING count(DISTINCT coalesce((to_jsonb(x)->>'person_id')::bigint,id))>1) d) ambiguous,
 (SELECT count(*) FROM %1$I.bookings b LEFT JOIN %1$I.customers x ON x.id=b.customer_id WHERE x.id IS NULL) missing,
 (SELECT count(DISTINCT (customer_id,b.branch_id)) FROM %1$I.bookings b JOIN %1$I.customers x ON x.id=b.customer_id WHERE b.branch_id<>x.branch_id) extra
FROM %1$I.customers c;
WITH links AS (
 SELECT id,branch_id,coalesce((to_jsonb(c)->>'person_id')::bigint,id) person FROM %1$I.customers c
), refs AS (
 SELECT 'booking' kind,customer_id FROM %1$I.bookings
 UNION ALL SELECT 'pass',customer_id FROM %1$I.visit_passes
 UNION ALL SELECT 'certificate',customer_id FROM %1$I.gift_certificates
 UNION ALL SELECT 'consent',customer_id FROM %1$I.customer_consents
 UNION ALL SELECT 'payment',customer_id FROM %1$I.payment_attempts
)
SELECT %2$s AS org,kind,count(*) refs,count(*) FILTER (WHERE l.id IS NULL) broken
 FROM refs r LEFT JOIN links l ON l.id=r.customer_id GROUP BY kind ORDER BY kind;
-- IDs only. A shared contact is a reason to ask, never a merge key.
SELECT %2$s AS org, array_agg(DISTINCT coalesce((to_jsonb(x)->>'person_id')::bigint,id) ORDER BY coalesce((to_jsonb(x)->>'person_id')::bigint,id)) review_ids
 FROM %1$I.customers x WHERE phone IS NOT NULL GROUP BY phone
 HAVING count(DISTINCT coalesce((to_jsonb(x)->>'person_id')::bigint,id))>1 ORDER BY review_ids;
$q$, 'org_'||organization_id,organization_id) FROM platform.organization_routes WHERE schema_version>=17 ORDER BY organization_id
\gexec
ROLLBACK;
