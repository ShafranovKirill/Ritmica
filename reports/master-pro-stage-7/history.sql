-- Historical rows in the three legacy organizations in the rehearsal archive.
-- Store only internal identifiers, times and counts in the operator inventory.
SELECT c.organization_id, c.id AS session, c.branch_id, c.performer_id, c.service_id,
       s.service_type, c.series_id, c.starts_at, c.ends_at, c.capacity, c.cancelled_at,
       b.id AS booking, b.customer_id, b.status
FROM public.class_sessions c
JOIN public.services s ON (s.organization_id,s.id)=(c.organization_id,c.service_id)
LEFT JOIN public.bookings b ON (b.organization_id,b.session_id)=(c.organization_id,c.id)
ORDER BY c.organization_id,c.id,b.id;
