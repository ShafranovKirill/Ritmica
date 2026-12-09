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
         j.args->'organization_id' = 'null'::jsonb AS has_platform_scope,
         CASE WHEN pg_input_is_valid(j.args->>'organization_id', 'bigint')
           THEN (j.args->>'organization_id')::bigint END AS explicit_org,
         CASE WHEN pg_input_is_valid(j.args->>'org', 'bigint')
           THEN (j.args->>'org')::bigint END AS old_org,
         CASE WHEN pg_input_is_valid(j.args->>'delivery_id', 'bigint')
           THEN (j.args->>'delivery_id')::bigint END AS delivery_id,
         CASE WHEN pg_input_is_valid(j.args->>'import_id', 'bigint')
           THEN (j.args->>'import_id')::bigint END AS import_id,
         CASE WHEN pg_input_is_valid(j.args->>'recipient_id', 'bigint')
           THEN (j.args->>'recipient_id')::bigint END AS recipient_id,
         CASE WHEN pg_input_is_valid(j.args->>'attempt_id', 'uuid')
           THEN (j.args->>'attempt_id')::uuid END AS attempt_id,
         CASE WHEN pg_input_is_valid(j.args->>'file_id', 'bigint')
           THEN (j.args->>'file_id')::bigint END AS file_id,
         CASE WHEN pg_input_is_valid(j.args->>'address_id', 'bigint')
           THEN (j.args->>'address_id')::bigint END AS address_id,
         CASE WHEN pg_input_is_valid(j.args->>'id', 'uuid')
           THEN (j.args->>'id')::uuid END AS operation_id,
         j.args ? 'delivery_id' AS has_delivery_id,
         (j.args ? 'revision') AND NOT (j.args ? 'version') AS has_legacy_revision,
         CASE WHEN pg_input_is_valid(j.args->>'after_organization_id', 'bigint')
           THEN (j.args->>'after_organization_id')::bigint END AS prune_cursor,
         CASE WHEN j.worker = 'Ritmica.Payments.Worker' THEN j.args->>'kind' END AS payment_kind,
         CASE WHEN pg_input_is_valid(j.args->>'id', 'bigint')
           THEN (j.args->>'id')::bigint END AS object_id
  FROM public.oban_jobs j
  WHERE j.state IN ('available', 'scheduled', 'executing', 'retryable')
), resolved AS (
  SELECT p.*,
    CASE
      WHEN d.system_purpose = 'workplace_login'
        AND p.worker IN ('Ritmica.Mail.Worker', 'Ritmica.Mail.Expiry', 'Ritmica.Mail.ReportWorker')
        THEN 'platform'
      WHEN p.has_explicit_org THEN
        CASE WHEN r.organization_id IS NOT NULL THEN 'scoped' ELSE 'review_unknown_scope' END
      WHEN p.worker = 'Ritmica.Waitlist.SMSWorker' AND o.organization_id IS NOT NULL THEN 'legacy'
      WHEN m.organization_id IS NOT NULL OR n.organization_id IS NOT NULL
        OR pay.organization_id IS NOT NULL OR obj.organization_id IS NOT NULL THEN 'legacy'
      WHEN a.organization_id IS NOT NULL THEN 'platform'
      WHEN p.worker IN ('Ritmica.Undo.Prune', 'Ritmica.Publication.MediaPrune') THEN
        CASE WHEN EXISTS (
          SELECT FROM platform.organization_routes route WHERE route.source = 'legacy'
            AND (p.worker = 'Ritmica.Publication.MediaPrune'
              OR (route.state = 'active' AND route.organization_id > COALESCE(p.prune_cursor, 0)))
        ) THEN 'maintenance_legacy_access' ELSE 'platform' END
      ELSE 'review_legacy_shape'
    END AS binding,
    COALESCE(r.organization_id, o.organization_id, m.organization_id,
             n.organization_id, pay.organization_id, obj.organization_id,
             a.organization_id) AS organization_id
  FROM pending p
  LEFT JOIN platform.organization_routes r ON r.organization_id = p.explicit_org
  LEFT JOIN platform.organization_routes o ON NOT p.has_explicit_org
    AND p.worker = 'Ritmica.Waitlist.SMSWorker' AND o.organization_id = p.old_org
  LEFT JOIN public.notification_deliveries d ON (
      NOT p.has_explicit_org
        AND p.worker IN ('Ritmica.Mail.Worker', 'Ritmica.Mail.Expiry', 'Ritmica.Notifications.Worker')
      OR p.worker = 'Ritmica.Mail.ReportWorker' AND p.has_platform_scope
    )
    AND d.id = p.delivery_id
  LEFT JOIN platform.legacy_email_delivery_routes m ON m.delivery_id = d.id
    AND p.worker IN ('Ritmica.Mail.Worker', 'Ritmica.Mail.Expiry')
  LEFT JOIN public.notification_rules n ON n.id = d.rule_id
    AND p.worker = 'Ritmica.Notifications.Worker'
  LEFT JOIN public.site_addresses a ON NOT p.has_explicit_org
    AND p.worker IN ('Ritmica.SiteAddresses.RegRu', 'Ritmica.SiteAddresses.PermanentCheck')
    AND a.id = p.address_id
  LEFT JOIN LATERAL (
    SELECT organization_id FROM public.analytics_deliveries
    WHERE p.worker = 'Ritmica.Analytics.Worker' AND id = p.delivery_id
    UNION ALL SELECT organization_id FROM public.direct_imports
    WHERE p.worker = 'Ritmica.Analytics.Worker' AND NOT p.has_delivery_id AND id = p.import_id
    UNION ALL SELECT organization_id FROM public.campaign_recipients
    WHERE p.worker = 'Ritmica.Campaigns.Worker' AND id = p.recipient_id
    UNION ALL SELECT organization_id FROM public.availability_days
    WHERE p.worker = 'Ritmica.Scheduling.Projection' AND p.has_legacy_revision AND id = p.object_id
    UNION ALL SELECT organization_id FROM public.email_challenges
    WHERE p.worker = 'Ritmica.EmailChallenges.Expiry' AND id = p.attempt_id
    UNION ALL SELECT min(f.organization_id) FROM public.client_email_changes c
    JOIN public.client_flows f ON f.id = c.flow_id
    WHERE p.worker = 'Ritmica.EmailIdentity.Expiry' AND c.operation = p.operation_id
    HAVING count(*) = 1
    UNION ALL SELECT organization_id FROM public.data_exchange_files
    WHERE p.worker = 'Ritmica.DataExchange.Worker' AND id = p.file_id
  ) obj ON NOT p.has_explicit_org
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
       greatest(0, extract(epoch FROM (transaction_timestamp() AT TIME ZONE 'UTC') - min(scheduled_at)))::bigint
         AS oldest_overdue_seconds
FROM resolved
GROUP BY binding, organization_id, worker, queue, state
ORDER BY binding, organization_id, worker, queue, state;

COMMIT;
