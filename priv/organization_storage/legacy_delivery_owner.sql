    CASE __row__.system_purpose
      WHEN 'workplace_login' THEN NULL
      WHEN 'challenge' THEN (SELECT c.organization_id FROM public.email_challenges c
        WHERE c.id::text = __row__.system_key)
      WHEN 'workplace_invite' THEN (SELECT i.organization_id FROM public.invitations i
        WHERE i.id::text = __row__.system_key)
      WHEN 'staff_invitation' THEN (SELECT i.organization_id FROM public.invitations i
        WHERE i.id::text = __row__.system_key)
      WHEN 'email_changed' THEN (
        SELECT min(a.organization_id) FROM public.email_audit_events a
        WHERE a.purpose = 'email_change' AND a.outcome = 'completed'
          AND __row__.system_key IN (a.operation_id::text || ':old', a.operation_id::text || ':new')
        HAVING count(DISTINCT a.organization_id) = 1 AND bool_and(a.organization_id IS NOT NULL)
      )
      ELSE (SELECT n.organization_id FROM public.notification_rules n
        JOIN public.booking_events e ON e.organization_id = n.organization_id
        WHERE n.id = __row__.rule_id AND e.id = __row__.event_id)
    END
