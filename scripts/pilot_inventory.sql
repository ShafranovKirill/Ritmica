\set ON_ERROR_STOP on
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;

-- Shared address and object routes survive either source. Report counts
-- without exporting tokens, external payment identifiers or job arguments.
SELECT r.organization_id, r.source, r.state, r.generation, r.schema_version,
       (SELECT count(*) FROM public.site_addresses a
        WHERE a.organization_id = r.organization_id AND a.kind = 'subdomain') AS subdomains,
       (SELECT count(*) FROM public.site_addresses a
        WHERE a.organization_id = r.organization_id AND a.kind = 'custom') AS custom_domains,
       (SELECT count(*) FROM public.site_addresses a
        WHERE a.organization_id = r.organization_id AND a.permanent) AS permanent_addresses,
       (SELECT count(*) FROM platform.organization_branch_paths p
        WHERE p.organization_id = r.organization_id AND p.currently_published) AS published_branch_paths,
       (SELECT count(*) FROM platform.calendar_link_routes c
        WHERE c.organization_id = r.organization_id) AS calendar_links,
       (SELECT count(*) FROM platform.payment_routes p
        WHERE p.organization_id = r.organization_id) AS payment_links,
       (SELECT count(*) FROM platform.payment_store_routes s
        WHERE s.organization_id = r.organization_id) AS historical_stores,
       (SELECT count(*) FROM platform.legacy_email_delivery_routes d
        WHERE d.organization_id = r.organization_id) AS legacy_mail_routes
FROM platform.organization_routes r
ORDER BY r.organization_id;

-- These counts are used to choose a legacy candidate and forecast its volume.
SELECT r.organization_id,
       (SELECT count(*) FROM public.branches b WHERE b.organization_id = r.organization_id) AS branches,
       (SELECT count(*) FROM public.bookings b WHERE b.organization_id = r.organization_id) AS bookings,
       (SELECT count(*) FROM public.payment_attempts p WHERE p.organization_id = r.organization_id
        AND p.status IN ('pending', 'review')) AS open_payment_attempts,
       (SELECT count(*) FROM public.payment_inbox i WHERE i.organization_id = r.organization_id) AS inbox_events
FROM platform.organization_routes r
WHERE r.source = 'legacy'
ORDER BY r.organization_id;

-- Keep unknown legacy families visible for operator review. Only classify the
-- supported shapes here. Runtime workers remain authoritative for execution.
WITH pending AS (
  SELECT j.worker, j.queue, j.state, j.scheduled_at,
         j.args ? 'organization_id' AS has_explicit_org,
         CASE WHEN pg_input_is_valid(j.args->>'organization_id', 'bigint')
           THEN (j.args->>'organization_id')::bigint END AS explicit_org,
         CASE WHEN pg_input_is_valid(j.args->>'org', 'bigint')
           THEN (j.args->>'org')::bigint END AS old_org,
         CASE WHEN pg_input_is_valid(j.args->>'delivery_id', 'bigint')
           THEN (j.args->>'delivery_id')::bigint END AS delivery_id,
         CASE WHEN j.worker = 'Ritmica.Payments.Worker' THEN j.args->>'kind' END AS payment_kind,
         CASE WHEN pg_input_is_valid(j.args->>'id', 'bigint')
           THEN (j.args->>'id')::bigint END AS object_id
  FROM public.oban_jobs j
  WHERE j.state IN ('available', 'scheduled', 'executing', 'retryable')
), resolved AS (
  SELECT p.*,
    CASE
      WHEN p.has_explicit_org THEN
        CASE WHEN r.organization_id IS NOT NULL THEN 'scoped' ELSE 'review_unknown_scope' END
      WHEN p.worker = 'Ritmica.Waitlist.SMSWorker' AND o.organization_id IS NOT NULL THEN 'legacy'
      WHEN m.organization_id IS NOT NULL OR n.organization_id IS NOT NULL
        OR pay.organization_id IS NOT NULL THEN 'legacy'
      WHEN d.system_purpose = 'workplace_login'
        AND p.worker IN ('Ritmica.Mail.Worker', 'Ritmica.Mail.Expiry') THEN 'platform'
      ELSE 'review_legacy_shape'
    END AS binding,
    COALESCE(r.organization_id, o.organization_id, m.organization_id,
             n.organization_id, pay.organization_id) AS organization_id
  FROM pending p
  LEFT JOIN platform.organization_routes r ON r.organization_id = p.explicit_org
  LEFT JOIN platform.organization_routes o ON NOT p.has_explicit_org
    AND p.worker = 'Ritmica.Waitlist.SMSWorker' AND o.organization_id = p.old_org
  LEFT JOIN public.notification_deliveries d ON NOT p.has_explicit_org
    AND p.worker IN ('Ritmica.Mail.Worker', 'Ritmica.Mail.Expiry', 'Ritmica.Notifications.Worker')
    AND d.id = p.delivery_id
  LEFT JOIN platform.legacy_email_delivery_routes m ON m.delivery_id = d.id
    AND p.worker IN ('Ritmica.Mail.Worker', 'Ritmica.Mail.Expiry')
  LEFT JOIN public.notification_rules n ON n.id = d.rule_id
    AND p.worker = 'Ritmica.Notifications.Worker'
  LEFT JOIN LATERAL (
    SELECT organization_id FROM public.payment_attempts
    WHERE p.payment_kind IN ('payment', 'expire') AND id = p.object_id
    UNION ALL SELECT organization_id FROM public.payment_refunds
    WHERE p.payment_kind = 'refund' AND id = p.object_id
    UNION ALL SELECT organization_id FROM public.payment_receipts
    WHERE p.payment_kind = 'receipt' AND id = p.object_id
    UNION ALL SELECT organization_id FROM public.payment_inbox
    WHERE p.payment_kind = 'inbox' AND id = p.object_id
    UNION ALL SELECT organization_id FROM public.pass_visits
    WHERE p.payment_kind = 'visit' AND id = p.object_id
    UNION ALL SELECT organization_id FROM public.shift_cancellations
    WHERE p.payment_kind = 'shift' AND id = p.object_id
  ) pay ON NOT p.has_explicit_org
)
SELECT binding, organization_id, worker, queue, state, count(*) AS jobs,
       min(scheduled_at) AS first_due_at,
       greatest(0, extract(epoch FROM transaction_timestamp() - min(scheduled_at)))::bigint
         AS oldest_overdue_seconds
FROM resolved
GROUP BY binding, organization_id, worker, queue, state
ORDER BY binding, organization_id, worker, queue, state;

COMMIT;
