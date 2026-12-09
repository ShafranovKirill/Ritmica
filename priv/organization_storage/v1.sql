-- PostgreSQL 17 studio baseline at Ritmica 8694231. Each section is one transactional statement.

CREATE SCHEMA __studio__;

-- statement

CREATE FUNCTION __studio__.audit_email_delivery_transition() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO pg_catalog AS $$
BEGIN
  IF NEW.email_template_version IS NOT NULL AND
     (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM NEW.status) THEN
    INSERT INTO __studio__.email_delivery_transitions
      (delivery_id, status, reason, attempts, smtp_reference, postbox_reference, occurred_at)
    VALUES (NEW.id, NEW.status, NEW.email_result, NEW.email_attempts,
      NEW.provider_id, NEW.email_postbox_id, timezone('UTC', now()));
  END IF;
  RETURN NEW;
END;
$$;

-- statement

CREATE FUNCTION __studio__.bump_public_catalog_revision() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO pg_catalog AS $$
DECLARE org_id bigint;
BEGIN
  org_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.organization_id ELSE NEW.organization_id END;
  IF EXISTS (SELECT 1 FROM public.organizations WHERE id = org_id) THEN
    INSERT INTO __studio__.public_catalog_revisions (organization_id, revision)
    VALUES (org_id, nextval('__studio__.public_catalog_revision_seq'))
    ON CONFLICT (organization_id) DO UPDATE SET revision = nextval('__studio__.public_catalog_revision_seq');
  END IF;
  RETURN NULL;
END;
$$;

-- statement

CREATE FUNCTION __studio__.ritmica_advance_booking_revision() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO pg_catalog AS $$
BEGIN
  IF ROW(NEW.status, NEW.payment_hold, NEW.comment, NEW.attendance,
         NEW.branch_id, NEW.performer_id, NEW.session_id, NEW.starts_at, NEW.ends_at)
     IS DISTINCT FROM
     ROW(OLD.status, OLD.payment_hold, OLD.comment, OLD.attendance,
         OLD.branch_id, OLD.performer_id, OLD.session_id, OLD.starts_at, OLD.ends_at)
  THEN
    NEW.revision := OLD.revision + 1;
  END IF;
  RETURN NEW;
END;
$$;

-- statement

CREATE FUNCTION __studio__.ritmica_capture_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO pg_catalog AS $$
DECLARE
  before_row jsonb := '{}'; after_row jsonb := '{}'; entity jsonb;
  delta jsonb; masked jsonb := '{}'; org bigint; branch bigint; actor bigint; origin text;
BEGIN
  IF TG_OP='INSERT' AND TG_TABLE_NAME IN ('branch_panel_preferences','dashboard_layouts','branch_overview_layouts') THEN
    RETURN NULL; -- lazily seeded defaults, preceding the real user change
  END IF;
  IF TG_TABLE_NAME='branches' THEN
IF (TG_OP='INSERT' AND NEW.logo_data IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.logo_data IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.logo_data IS DISTINCT FROM NEW.logo_data) THEN
  masked := masked || jsonb_build_object('logo_data', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.logo_data := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.logo_data := NULL; END IF;

END IF;
IF TG_TABLE_NAME='performers' THEN
IF (TG_OP='INSERT' AND NEW.photo_data IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.photo_data IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.photo_data IS DISTINCT FROM NEW.photo_data) THEN
  masked := masked || jsonb_build_object('photo_data', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.photo_data := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.photo_data := NULL; END IF;

IF (TG_OP='INSERT' AND NEW.thumbnail_data IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.thumbnail_data IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.thumbnail_data IS DISTINCT FROM NEW.thumbnail_data) THEN
  masked := masked || jsonb_build_object('thumbnail_data', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.thumbnail_data := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.thumbnail_data := NULL; END IF;

END IF;
IF TG_TABLE_NAME='services' THEN
IF (TG_OP='INSERT' AND NEW.photo_data IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.photo_data IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.photo_data IS DISTINCT FROM NEW.photo_data) THEN
  masked := masked || jsonb_build_object('photo_data', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.photo_data := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.photo_data := NULL; END IF;

IF (TG_OP='INSERT' AND NEW.public_description_html IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.public_description_html IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.public_description_html IS DISTINCT FROM NEW.public_description_html) THEN
  masked := masked || jsonb_build_object('public_description_html', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.public_description_html := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.public_description_html := NULL; END IF;

END IF;
IF TG_TABLE_NAME='publications' THEN
IF (TG_OP='INSERT' AND NEW.draft IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.draft IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.draft IS DISTINCT FROM NEW.draft) THEN
  masked := masked || jsonb_build_object('draft', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.draft := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.draft := NULL; END IF;

END IF;
IF TG_TABLE_NAME='publication_versions' THEN
IF (TG_OP='INSERT' AND NEW.content IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.content IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.content IS DISTINCT FROM NEW.content) THEN
  masked := masked || jsonb_build_object('content', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.content := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.content := NULL; END IF;

END IF;
IF TG_TABLE_NAME='data_exchange_files' THEN
IF (TG_OP='INSERT' AND NEW.content IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.content IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.content IS DISTINCT FROM NEW.content) THEN
  masked := masked || jsonb_build_object('content', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.content := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.content := NULL; END IF;

IF (TG_OP='INSERT' AND NEW.result IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.result IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.result IS DISTINCT FROM NEW.result) THEN
  masked := masked || jsonb_build_object('result', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.result := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.result := NULL; END IF;

END IF;
IF TG_TABLE_NAME='staff_personnel' THEN
IF (TG_OP='INSERT' AND NEW.passport IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.passport IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.passport IS DISTINCT FROM NEW.passport) THEN
  masked := masked || jsonb_build_object('passport', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.passport := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.passport := NULL; END IF;

IF (TG_OP='INSERT' AND NEW.tax_id IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.tax_id IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.tax_id IS DISTINCT FROM NEW.tax_id) THEN
  masked := masked || jsonb_build_object('tax_id', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.tax_id := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.tax_id := NULL; END IF;

IF (TG_OP='INSERT' AND NEW.insurance_number IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.insurance_number IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.insurance_number IS DISTINCT FROM NEW.insurance_number) THEN
  masked := masked || jsonb_build_object('insurance_number', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.insurance_number := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.insurance_number := NULL; END IF;

END IF;
IF TG_TABLE_NAME='notes' THEN
IF (TG_OP='INSERT' AND NEW.body IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.body IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.body IS DISTINCT FROM NEW.body) THEN
  masked := masked || jsonb_build_object('body', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.body := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.body := NULL; END IF;

END IF;
IF TG_TABLE_NAME='workplace_credentials' THEN
IF (TG_OP='INSERT' AND NEW.password_hash IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.password_hash IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.password_hash IS DISTINCT FROM NEW.password_hash) THEN
  masked := masked || jsonb_build_object('password_hash', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.password_hash := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.password_hash := NULL; END IF;

END IF;
IF TG_TABLE_NAME='payment_stores' THEN
IF (TG_OP='INSERT' AND NEW.encrypted_key IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.encrypted_key IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.encrypted_key IS DISTINCT FROM NEW.encrypted_key) THEN
  masked := masked || jsonb_build_object('encrypted_key', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.encrypted_key := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.encrypted_key := NULL; END IF;

IF (TG_OP='INSERT' AND NEW.secret_ref IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.secret_ref IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.secret_ref IS DISTINCT FROM NEW.secret_ref) THEN
  masked := masked || jsonb_build_object('secret_ref', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.secret_ref := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.secret_ref := NULL; END IF;

END IF;
IF TG_TABLE_NAME='payment_receipts' THEN
IF (TG_OP='INSERT' AND NEW.payload IS NOT NULL) OR
   (TG_OP='DELETE' AND OLD.payload IS NOT NULL) OR
   (TG_OP='UPDATE' AND OLD.payload IS DISTINCT FROM NEW.payload) THEN
  masked := masked || jsonb_build_object('payload', '{}'::jsonb);
END IF;
IF TG_OP <> 'INSERT' THEN OLD.payload := NULL; END IF;
IF TG_OP <> 'DELETE' THEN NEW.payload := NULL; END IF;

END IF;
  IF TG_OP <> 'INSERT' THEN before_row := to_jsonb(OLD); END IF;
  IF TG_OP <> 'DELETE' THEN after_row := to_jsonb(NEW); END IF;
  entity := CASE WHEN TG_OP = 'DELETE' THEN before_row ELSE after_row END;
  SELECT jsonb_object_agg(k, CASE WHEN k = ANY(ARRAY[
    'enabled','visible','active','widgets','shortcuts','compact_widgets','favorites',
    'duration_minutes','capacity','starts_at','ends_at','percent','points','price_minor',
    'amount_minor','available_minor','priority','granted','public','currency','day','weekday',
    'time_zone','booking_step_minutes','booking_horizon_days','booking_notice_minutes','status','attendance','seats'])
    OR (k='name' AND TG_TABLE_NAME IN ('services','service_categories','branches','organizations'))
    OR (k='position' AND TG_TABLE_NAME IN ('service_categories','branch_category_settings'))
    THEN jsonb_build_object('before',before_row->k,'after',after_row->k)
    ELSE '{}'::jsonb END)
    INTO delta FROM jsonb_object_keys(before_row || after_row) AS k
    WHERE nullif(before_row->k,'null') IS DISTINCT FROM nullif(after_row->k,'null')
      AND k <> ALL(ARRAY['id','organization_id','inserted_at','updated_at','revision','dispatched_at',
                          'fingerprint','token_hash','token_digest','webhook_token','password_failures','last_failure','client_session_version']);
  delta := coalesce(delta,'{}') || masked;
  IF TG_OP = 'UPDATE' AND delta = '{}' THEN RETURN NULL; END IF;
  branch := (entity->>'branch_id')::bigint;
  org := CASE WHEN TG_TABLE_NAME = 'organizations' THEN (entity->>'id')::bigint ELSE (entity->>'organization_id')::bigint END;
  IF org IS NULL AND branch IS NOT NULL THEN SELECT organization_id INTO org FROM __studio__.branches WHERE id=branch; END IF;
  IF TG_TABLE_NAME = 'wait_invitations' THEN
    SELECT organization_id,branch_id INTO org,branch FROM __studio__.wait_entries WHERE id=(entity->>'entry_id')::bigint;
    IF TG_OP = 'UPDATE' AND (delta - ARRAY['delivery_status','provider_id','recipient_digest','recipient_hint']) = '{}'::jsonb THEN RETURN NULL; END IF;
  END IF;
  actor := nullif(current_setting('ritmica.actor', true),'')::bigint;
  origin := coalesce(nullif(current_setting('ritmica.initiator',true),''),'system');
  INSERT INTO __studio__.audit_events (actor_id,organization_id,branch_id,subject_type,subject_id,action,initiator,changes,inserted_at,capture_transaction,operation)
    VALUES (actor,org,branch,TG_ARGV[0],(entity->>TG_ARGV[1])::bigint,
            TG_ARGV[0] || CASE TG_OP WHEN 'INSERT' THEN '.created' WHEN 'UPDATE' THEN '.updated' ELSE '.deleted' END,
            origin,coalesce(delta,'{}'),clock_timestamp() AT TIME ZONE 'UTC',txid_current(),lower(TG_OP));
  RETURN NULL;
END
$$;

-- statement

CREATE FUNCTION __studio__.ritmica_capture_visit() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO pg_catalog AS $$
DECLARE captured record;
BEGIN
  SELECT * INTO captured FROM __studio__.audit_events WHERE capture_transaction=txid_current()
    AND subject_type='booking' AND subject_id=NEW.booking_id AND organization_id=NEW.organization_id
    ORDER BY id DESC LIMIT 1;
  IF FOUND THEN
    NEW.audit_changes := captured.changes;
    DELETE FROM __studio__.audit_events WHERE id=captured.id;
  END IF;
  NEW.audit_initiator := coalesce(nullif(current_setting('ritmica.initiator',true),''),'system');
  NEW.audit_actor_id := nullif(current_setting('ritmica.actor',true),'')::bigint;
  RETURN NEW;
END
$$;

-- statement

CREATE FUNCTION __studio__.ritmica_describe_event() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO pg_catalog AS $$
DECLARE captured record;
BEGIN
  IF NEW.capture_transaction IS NOT NULL THEN RETURN NEW; END IF;
  IF NEW.action LIKE 'integration.%' THEN
    NEW.subject_key := split_part(NEW.action,'.',2); NEW.subject_type := 'platform_integration';
  ELSIF NEW.subject_id IS NULL AND NEW.action IN ('workplace.login','identity.login','workplace.staff_login','identity.client_login','workplace.address_provisioned') THEN
    NEW.subject_id := NEW.actor_id; NEW.subject_type := 'account';
  END IF;
  NEW.subject_type := coalesce(NEW.subject_type, CASE WHEN NEW.subject_id IS NOT NULL THEN __studio__.ritmica_subject_type(NEW.action) END);
  NEW.initiator := coalesce(NEW.initiator, nullif(current_setting('ritmica.initiator',true),''),
                            CASE WHEN NEW.actor_id IS NOT NULL THEN 'account' ELSE 'unknown' END);
  SELECT * INTO captured FROM __studio__.audit_events
    WHERE capture_transaction = txid_current() AND organization_id IS NOT DISTINCT FROM NEW.organization_id
      AND NEW.action NOT IN ('xlsx.export_downloaded','identity.login','workplace.login','workplace.staff_login','identity.client_login')
      AND subject_type = NEW.subject_type AND subject_id = NEW.subject_id
      AND (NEW.branch_id IS NULL OR branch_id = NEW.branch_id)
    ORDER BY id DESC LIMIT 1;
  IF FOUND THEN
    NEW.operation := captured.operation;
    NEW.changes := captured.changes || NEW.changes;
    NEW.branch_id := coalesce(NEW.branch_id,captured.branch_id);
    DELETE FROM __studio__.audit_events WHERE id = captured.id;
  END IF;
  RETURN NEW;
END
$$;

-- statement

CREATE FUNCTION __studio__.ritmica_refresh_inherited_prices() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO pg_catalog AS $$
BEGIN
  UPDATE __studio__.offerings SET price_minor = NEW.price_min_minor
  WHERE service_id = NEW.id AND inherits_price;
  RETURN NEW;
END;
$$;

-- statement

CREATE FUNCTION __studio__.ritmica_subject_type(action text) RETURNS text
    LANGUAGE sql IMMUTABLE
    SET search_path TO pg_catalog AS $$
  SELECT CASE
    WHEN action = 'publication.activated' THEN 'publication_version'
    WHEN action = 'onboarding.finished' THEN 'onboarding_draft'
    WHEN action = 'schedule.online_hours_saved' THEN 'online_hours'
    WHEN action = 'schedule.break_skipped' THEN 'schedule_rule'
    WHEN action = 'notification_rules.permission_changed' THEN 'membership'
    WHEN action = 'payment.cancellation_policy_updated' THEN 'service'
    WHEN action IN ('workplace.staff_credentials_updated','workplace.operator_entered') THEN 'account'
    WHEN action IN ('organization_name.undo','analytics.disconnected','catalog.visibility_updated','onboarding.updated')
      OR split_part(action,'.',1) IN ('network','role') THEN 'organization'
    WHEN action = 'operator_branch.undo' THEN 'branch'
    WHEN split_part(action,'.',1) = 'analytics' THEN 'analytics_connection'
    WHEN split_part(action,'.',1) = 'xlsx' THEN 'data_exchange_file'
    WHEN split_part(action,'.',1) = 'payroll' THEN 'payroll_statement'
    WHEN split_part(action,'.',1) = 'visit' THEN 'booking'
    WHEN split_part(action,'.',1) IN ('branch_catalog','workplace','identity','integration') THEN NULL
    ELSE split_part(action,'.',1)
  END
$$;




-- statement

CREATE TABLE __studio__.analytics_connections (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    counter_id bigint,
    goals jsonb NOT NULL,
    direct_login character varying(255),
    secret_ref character varying(255) NOT NULL,
    time_zone character varying(255) NOT NULL,
    currency character varying(255) NOT NULL,
    include_vat boolean NOT NULL,
    model character varying(255) NOT NULL,
    active boolean NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.analytics_connections_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.analytics_connections_id_seq OWNED BY __studio__.analytics_connections.id;

-- statement

CREATE TABLE __studio__.analytics_deliveries (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    event_id bigint NOT NULL,
    connection_id bigint NOT NULL,
    status character varying(255) NOT NULL,
    upload_id character varying(255),
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.analytics_deliveries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.analytics_deliveries_id_seq OWNED BY __studio__.analytics_deliveries.id;

-- statement

CREATE TABLE __studio__.audit_events (
    id bigint NOT NULL,
    organization_id bigint,
    actor_id bigint,
    action character varying(255) NOT NULL,
    subject_id bigint,
    inserted_at timestamp without time zone NOT NULL,
    branch_id bigint,
    operation character varying(255),
    subject_key character varying(255),
    subject_type character varying(255),
    initiator character varying(255),
    changes jsonb DEFAULT '{}'::jsonb NOT NULL,
    capture_transaction bigint
);

-- statement

CREATE SEQUENCE __studio__.audit_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.audit_events_id_seq OWNED BY __studio__.audit_events.id;

-- statement

CREATE TABLE __studio__.availability_days (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    day date NOT NULL,
    revision bigint DEFAULT 1 NOT NULL,
    projected_revision bigint,
    intervals jsonb[]
);

-- statement

CREATE SEQUENCE __studio__.availability_days_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.availability_days_id_seq OWNED BY __studio__.availability_days.id;

-- statement

CREATE TABLE __studio__.benefit_types (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    kind text NOT NULL,
    name text NOT NULL,
    price_minor bigint,
    nominal_minor bigint,
    currency text NOT NULL,
    terms jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    owner_branch_id bigint,
    branch_ids bigint[] DEFAULT ARRAY[]::bigint[] NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.benefit_types_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.benefit_types_id_seq OWNED BY __studio__.benefit_types.id;

-- statement

CREATE TABLE __studio__.booking_attributions (
    organization_id bigint NOT NULL,
    booking_id bigint NOT NULL,
    origin_booking_id bigint NOT NULL,
    connection_id bigint NOT NULL,
    campaign_ref bigint,
    client_id character varying(255),
    yclid character varying(255),
    tags jsonb NOT NULL
);

-- statement

CREATE TABLE __studio__.booking_categories (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    name character varying(255) NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.booking_categories_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.booking_categories_id_seq OWNED BY __studio__.booking_categories.id;

-- statement

CREATE TABLE __studio__.booking_commands (
    organization_id bigint NOT NULL,
    operation character varying(255) NOT NULL,
    key character varying(255) NOT NULL,
    fingerprint bytea NOT NULL,
    result jsonb
);

-- statement

CREATE TABLE __studio__.booking_events (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    booking_id bigint NOT NULL,
    related_booking_id bigint,
    actor_id bigint,
    initiative character varying(255) NOT NULL,
    kind character varying(255) NOT NULL,
    reason text,
    inserted_at timestamp without time zone NOT NULL,
    refund_id bigint,
    refund_amount_minor bigint,
    change jsonb,
    audit_changes jsonb DEFAULT '{}'::jsonb NOT NULL,
    audit_initiator character varying(255),
    audit_actor_id bigint
);

-- statement

CREATE SEQUENCE __studio__.booking_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.booking_events_id_seq OWNED BY __studio__.booking_events.id;

-- statement

CREATE TABLE __studio__.booking_funnel_events (
    form_id bigint NOT NULL,
    version_id bigint NOT NULL,
    journey uuid NOT NULL,
    step character varying(255) NOT NULL,
    source character varying(255) NOT NULL,
    link_key character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE TABLE __studio__.booking_media (
    id uuid NOT NULL,
    form_id bigint NOT NULL,
    kind character varying(255) NOT NULL,
    attached_at timestamp without time zone,
    band bytea NOT NULL,
    original bytea NOT NULL,
    small bytea NOT NULL,
    medium bytea NOT NULL,
    large bytea NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE TABLE __studio__.booking_reservations (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    parent_booking_id bigint NOT NULL,
    occupancy_id bigint NOT NULL,
    service_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    starts_at timestamp without time zone NOT NULL,
    ends_at timestamp without time zone NOT NULL,
    buffer_after_minutes integer NOT NULL,
    cancelled_at timestamp without time zone,
    converted_booking_id bigint,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.booking_reservations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.booking_reservations_id_seq OWNED BY __studio__.booking_reservations.id;

-- statement

CREATE TABLE __studio__.booking_series_templates (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    name character varying(100) NOT NULL,
    frequency character varying(255) NOT NULL,
    "interval" integer NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT valid_series_pattern CHECK ((((frequency)::text = ANY ((ARRAY['day'::character varying, 'week'::character varying, 'month'::character varying])::text[])) AND (("interval" >= 1) AND ("interval" <= 365))))
);

-- statement

CREATE SEQUENCE __studio__.booking_series_templates_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.booking_series_templates_id_seq OWNED BY __studio__.booking_series_templates.id;

-- statement

CREATE TABLE __studio__.bookings (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    service_id bigint NOT NULL,
    customer_id bigint NOT NULL,
    performer_id bigint,
    session_id bigint,
    occupancy_id bigint,
    rescheduled_from_id bigint,
    actor_id bigint,
    source character varying(255) NOT NULL,
    status character varying(255) DEFAULT 'confirmed'::character varying NOT NULL,
    starts_at timestamp without time zone NOT NULL,
    ends_at timestamp without time zone NOT NULL,
    price_minor bigint NOT NULL,
    currency character varying(255) NOT NULL,
    terms jsonb NOT NULL,
    comment text,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    payment_hold boolean DEFAULT false NOT NULL,
    revision bigint DEFAULT 1 NOT NULL,
    attendance character varying(255) DEFAULT 'waiting'::character varying NOT NULL,
    attendance_actor_id bigint,
    attendance_changed_at timestamp without time zone,
    seats integer DEFAULT 1 NOT NULL,
    editor_fields jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT booking_shape CHECK (((((session_id IS NULL) AND (occupancy_id IS NOT NULL) AND (performer_id IS NOT NULL)) OR ((session_id IS NOT NULL) AND (occupancy_id IS NULL) AND (performer_id IS NULL))) AND ((status)::text = ANY ((ARRAY['confirmed'::character varying, 'cancelled'::character varying, 'completed'::character varying, 'no_show'::character varying])::text[])) AND ((source)::text = ANY ((ARRAY['staff'::character varying, 'guest'::character varying, 'customer'::character varying])::text[])) AND (starts_at < ends_at) AND (price_minor >= 0) AND ((currency)::text ~ '^[A-Z]{3}$'::text))),
    CONSTRAINT bookings_valid_seats CHECK (((seats > 0) AND ((session_id IS NOT NULL) OR (seats = 1)))),
    CONSTRAINT payment_hold_status CHECK (((NOT payment_hold) OR ((status)::text = 'confirmed'::text))),
    CONSTRAINT valid_operational_attendance CHECK (((attendance)::text = ANY ((ARRAY['waiting'::character varying, 'acknowledged'::character varying, 'arrived'::character varying])::text[])))
);

-- statement

CREATE SEQUENCE __studio__.bookings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.bookings_id_seq OWNED BY __studio__.bookings.id;

-- statement

CREATE TABLE __studio__.branch_category_settings (
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    category_id bigint NOT NULL,
    "position" integer,
    visible boolean DEFAULT true NOT NULL
);

-- statement

CREATE TABLE __studio__.branch_overview_layouts (
    account_id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    widgets character varying(255)[] NOT NULL
);

-- statement

CREATE TABLE __studio__.branch_panel_preferences (
    account_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    enabled boolean DEFAULT false NOT NULL,
    favorites character varying(255)[] NOT NULL
);

-- statement

CREATE TABLE __studio__.branches (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    name character varying(255) NOT NULL,
    time_zone character varying(255) NOT NULL,
    address character varying(255),
    "default" boolean DEFAULT false NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    booking_step_minutes integer DEFAULT 15 NOT NULL,
    booking_horizon_days integer DEFAULT 60 NOT NULL,
    booking_notice_minutes integer DEFAULT 0 NOT NULL,
    cancellation_notice_minutes integer DEFAULT 0 NOT NULL,
    phone character varying(255),
    logo_data text,
    description text,
    CONSTRAINT booking_policy CHECK ((((booking_step_minutes >= 1) AND (booking_step_minutes <= 1440)) AND (booking_horizon_days >= 0) AND (booking_notice_minutes >= 0) AND (cancellation_notice_minutes >= 0)))
);

-- statement

CREATE SEQUENCE __studio__.branches_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.branches_id_seq OWNED BY __studio__.branches.id;

-- statement

CREATE TABLE __studio__.calendar_links (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    account_id bigint NOT NULL,
    token_hash bytea NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.calendar_links_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.calendar_links_id_seq OWNED BY __studio__.calendar_links.id;

-- statement

CREATE TABLE __studio__.campaign_recipients (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    campaign_id bigint NOT NULL,
    customer_id bigint NOT NULL,
    status character varying(255) NOT NULL,
    provider_id character varying(255),
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    skip_reason text
);

-- statement

CREATE SEQUENCE __studio__.campaign_recipients_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.campaign_recipients_id_seq OWNED BY __studio__.campaign_recipients.id;

-- statement

CREATE TABLE __studio__.campaigns (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    request_key character varying(255) NOT NULL,
    segment_id bigint NOT NULL,
    actor_id bigint NOT NULL,
    channel character varying(255) NOT NULL,
    body text NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.campaigns_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.campaigns_id_seq OWNED BY __studio__.campaigns.id;

-- statement

CREATE TABLE __studio__.cash_entries (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    attempt_id bigint NOT NULL,
    refund_id bigint,
    actor_id bigint,
    kind character varying(255) NOT NULL,
    amount_minor bigint NOT NULL,
    currency character varying(255) NOT NULL,
    reference uuid NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT cash_entries_shape CHECK ((((kind)::text = ANY ((ARRAY['charge'::character varying, 'refund'::character varying])::text[])) AND (amount_minor > 0)))
);

-- statement

CREATE SEQUENCE __studio__.cash_entries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.cash_entries_id_seq OWNED BY __studio__.cash_entries.id;

-- statement

CREATE TABLE __studio__.certificate_entries (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    certificate_id bigint NOT NULL,
    booking_id bigint,
    actor_id bigint NOT NULL,
    operation character varying(255) NOT NULL,
    delta_minor bigint NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.certificate_entries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.certificate_entries_id_seq OWNED BY __studio__.certificate_entries.id;

-- statement

CREATE TABLE __studio__.class_series (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    service_id bigint NOT NULL,
    name character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.class_series_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.class_series_id_seq OWNED BY __studio__.class_series.id;

-- statement

CREATE TABLE __studio__.class_sessions (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    service_id bigint NOT NULL,
    series_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    occupancy_id bigint NOT NULL,
    starts_at timestamp without time zone NOT NULL,
    ends_at timestamp without time zone NOT NULL,
    buffer_before_minutes integer NOT NULL,
    buffer_after_minutes integer NOT NULL,
    capacity integer NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    cancelled_at timestamp without time zone,
    attendance_closed_at timestamp without time zone,
    attendance_capacity integer,
    public_booking_mode character varying(255) DEFAULT 'online'::character varying NOT NULL,
    CONSTRAINT class_sessions_attendance_snapshot CHECK ((((attendance_closed_at IS NULL) AND (attendance_capacity IS NULL)) OR ((attendance_closed_at IS NOT NULL) AND (attendance_capacity IS NOT NULL) AND (attendance_capacity > 0)))),
    CONSTRAINT class_sessions_public_booking_mode CHECK (((public_booking_mode)::text = ANY ((ARRAY['online'::character varying, 'phone'::character varying, 'hidden'::character varying])::text[]))),
    CONSTRAINT session_shape CHECK (((starts_at < ends_at) AND (capacity > 0) AND (buffer_before_minutes >= 0) AND (buffer_after_minutes >= 0)))
);

-- statement

CREATE SEQUENCE __studio__.class_sessions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.class_sessions_id_seq OWNED BY __studio__.class_sessions.id;

-- statement

CREATE TABLE __studio__.client_attempts (
    id bigint NOT NULL,
    flow_id bigint NOT NULL,
    provider character varying(255) NOT NULL,
    state character varying(255) NOT NULL,
    launch_hash bytea,
    callback_hash bytea,
    status character varying(255) NOT NULL,
    tries integer DEFAULT 0 NOT NULL,
    polled_at timestamp without time zone,
    expires_at timestamp without time zone NOT NULL,
    phone character varying(255),
    code_digest bytea,
    provider_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.client_attempts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.client_attempts_id_seq OWNED BY __studio__.client_attempts.id;

-- statement

CREATE TABLE __studio__.client_credentials (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    account_id bigint NOT NULL,
    provider character varying(255) NOT NULL,
    subject character varying(255) NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.client_credentials_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.client_credentials_id_seq OWNED BY __studio__.client_credentials.id;

-- statement

CREATE TABLE __studio__.client_email_changes (
    flow_id bigint NOT NULL,
    account_id bigint NOT NULL,
    credential_version uuid NOT NULL,
    new_address text NOT NULL,
    normalized text NOT NULL,
    approved boolean DEFAULT false NOT NULL,
    expires_at timestamp without time zone NOT NULL,
    operation uuid NOT NULL
);

-- statement

CREATE TABLE __studio__.client_flows (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    token_hash bytea NOT NULL,
    return_to text NOT NULL,
    selection jsonb NOT NULL,
    purpose character varying(255) DEFAULT 'booking'::character varying NOT NULL,
    expires_at timestamp without time zone NOT NULL,
    account_id bigint,
    phone character varying(255),
    contact_source character varying(255),
    social_provider character varying(255),
    inserted_at timestamp without time zone NOT NULL,
    attribution jsonb,
    session_version bigint DEFAULT 0 NOT NULL,
    authenticated_at timestamp without time zone,
    authentication_method character varying(255),
    form_id bigint
);

-- statement

CREATE SEQUENCE __studio__.client_flows_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.client_flows_id_seq OWNED BY __studio__.client_flows.id;

-- statement

CREATE TABLE __studio__.customer_bonus_entries (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    booking_id bigint NOT NULL,
    customer_id bigint NOT NULL,
    actor_id bigint NOT NULL,
    points integer NOT NULL,
    reason character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.customer_bonus_entries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.customer_bonus_entries_id_seq OWNED BY __studio__.customer_bonus_entries.id;

-- statement

CREATE TABLE __studio__.customer_categories (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    name character varying(255) NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.customer_categories_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.customer_categories_id_seq OWNED BY __studio__.customer_categories.id;

-- statement

CREATE TABLE __studio__.customer_consents (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    customer_id bigint NOT NULL,
    actor_id bigint,
    purpose character varying(255) NOT NULL,
    policy_version character varying(255) NOT NULL,
    granted boolean NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.customer_consents_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.customer_consents_id_seq OWNED BY __studio__.customer_consents.id;

-- statement

CREATE TABLE __studio__.customer_discounts (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    customer_id bigint NOT NULL,
    service_id bigint NOT NULL,
    name character varying(255) NOT NULL,
    priority integer NOT NULL,
    combinable boolean NOT NULL,
    percent integer NOT NULL,
    revision integer NOT NULL,
    CONSTRAINT discount_percent CHECK (((percent >= 0) AND (percent <= 100)))
);

-- statement

CREATE SEQUENCE __studio__.customer_discounts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.customer_discounts_id_seq OWNED BY __studio__.customer_discounts.id;

-- statement

CREATE TABLE __studio__.customer_email_contacts (
    customer_id bigint NOT NULL,
    organization_id bigint NOT NULL,
    choice character varying(255) NOT NULL,
    address character varying(255),
    version uuid NOT NULL,
    consent_version character varying(255) NOT NULL,
    enabled_at timestamp without time zone,
    revoked_at timestamp without time zone,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT customer_email_contacts_source CHECK (((((choice)::text = 'local'::text) AND (address IS NOT NULL)) OR (((choice)::text = ANY ((ARRAY['account'::character varying, 'disabled'::character varying])::text[])) AND (address IS NULL))))
);

-- statement

CREATE TABLE __studio__.customer_segments (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    name character varying(255) NOT NULL,
    criteria jsonb NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.customer_segments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.customer_segments_id_seq OWNED BY __studio__.customer_segments.id;

-- statement

CREATE TABLE __studio__.customers (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    performer_id bigint,
    account_id bigint,
    name character varying(255) NOT NULL,
    phone character varying(255) NOT NULL,
    phone_source character varying(255) DEFAULT 'manual'::character varying NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    category_id bigint,
    stage character varying(255) DEFAULT 'new'::character varying NOT NULL,
    contact_email character varying(255),
    CONSTRAINT customer_phone CHECK ((((phone)::text ~ '^[+][1-9][0-9]{7,14}$'::text) AND ((phone_source)::text = ANY ((ARRAY['manual'::character varying, 'verified'::character varying])::text[]))))
);

-- statement

CREATE SEQUENCE __studio__.customers_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.customers_id_seq OWNED BY __studio__.customers.id;

-- statement

CREATE TABLE __studio__.dashboard_layouts (
    account_id bigint NOT NULL,
    organization_id bigint NOT NULL,
    widgets character varying(255)[] NOT NULL,
    shortcuts character varying(255)[] NOT NULL,
    compact_widgets character varying(255)[] DEFAULT ARRAY['statuses'::character varying, 'shortcuts'::character varying] NOT NULL
);

-- statement

CREATE TABLE __studio__.data_exchange_files (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    actor_id bigint NOT NULL,
    kind character varying(255) NOT NULL,
    operation character varying(255) NOT NULL,
    fingerprint bytea,
    content bytea,
    result jsonb,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.data_exchange_files_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.data_exchange_files_id_seq OWNED BY __studio__.data_exchange_files.id;

-- statement

CREATE TABLE __studio__.direct_costs (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    connection_id bigint NOT NULL,
    campaign_ref bigint NOT NULL,
    campaign_name character varying(255),
    day date NOT NULL,
    amount_minor bigint NOT NULL,
    CONSTRAINT direct_amount CHECK ((amount_minor >= 0))
);

-- statement

CREATE SEQUENCE __studio__.direct_costs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.direct_costs_id_seq OWNED BY __studio__.direct_costs.id;

-- statement

CREATE TABLE __studio__.direct_imports (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    connection_id bigint NOT NULL,
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    status character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.direct_imports_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.direct_imports_id_seq OWNED BY __studio__.direct_imports.id;

-- statement

CREATE TABLE __studio__.email_audit_events (
    id bigint NOT NULL,
    account_id bigint,
    organization_id bigint,
    operation_id uuid,
    purpose character varying(255) NOT NULL,
    outcome character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.email_audit_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.email_audit_events_id_seq OWNED BY __studio__.email_audit_events.id;

-- statement

CREATE TABLE __studio__.email_challenges (
    id uuid NOT NULL,
    flow_id bigint NOT NULL,
    organization_id bigint NOT NULL,
    account_id bigint,
    purpose character varying(255) NOT NULL,
    address_key bytea NOT NULL,
    ip_key bytea NOT NULL,
    address_payload bytea,
    digest bytea,
    context jsonb DEFAULT '{}'::jsonb NOT NULL,
    status character varying(255) NOT NULL,
    deliverable boolean NOT NULL,
    tries integer DEFAULT 0 NOT NULL,
    expires_at timestamp without time zone NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE TABLE __studio__.email_contact_drafts (
    flow_id bigint NOT NULL,
    organization_id bigint NOT NULL,
    account_id bigint,
    customer_id bigint,
    choice character varying(255) NOT NULL,
    address character varying(255),
    version uuid NOT NULL,
    CONSTRAINT email_contact_drafts_source CHECK (((((choice)::text = 'local'::text) AND (address IS NOT NULL)) OR (((choice)::text = ANY ((ARRAY['account'::character varying, 'disabled'::character varying])::text[])) AND (address IS NULL))))
);

-- statement

CREATE TABLE __studio__.email_delivery_transitions (
    id bigint NOT NULL,
    delivery_id bigint,
    status character varying(255) NOT NULL,
    reason character varying(255),
    attempts integer NOT NULL,
    smtp_reference character varying(255),
    postbox_reference character varying(255),
    occurred_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.email_delivery_transitions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.email_delivery_transitions_id_seq OWNED BY __studio__.email_delivery_transitions.id;

-- statement

CREATE TABLE __studio__.gift_certificates (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    customer_id bigint NOT NULL,
    actor_id bigint NOT NULL,
    account_branch_id bigint NOT NULL,
    nominal_minor bigint NOT NULL,
    available_minor bigint NOT NULL,
    currency character varying(255) NOT NULL,
    policy jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT certificate_balance CHECK ((available_minor <= nominal_minor)),
    CONSTRAINT gift_certificates_shape CHECK (((nominal_minor > 0) AND (available_minor >= 0)))
);

-- statement

CREATE SEQUENCE __studio__.gift_certificates_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.gift_certificates_id_seq OWNED BY __studio__.gift_certificates.id;

-- statement

CREATE TABLE __studio__.invitation_branches (
    organization_id bigint NOT NULL,
    invitation_id bigint NOT NULL,
    branch_id bigint NOT NULL
);

-- statement

CREATE TABLE __studio__.membership_branches (
    organization_id bigint NOT NULL,
    membership_id bigint NOT NULL,
    branch_id bigint NOT NULL
);

-- statement

CREATE TABLE __studio__.notes (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint,
    performer_id bigint,
    service_id bigint,
    customer_id bigint,
    author_id bigint NOT NULL,
    body text NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    booking_id bigint,
    session_id bigint,
    series_id bigint,
    CONSTRAINT one_note_subject CHECK ((num_nonnulls(branch_id, performer_id, service_id, customer_id, booking_id, session_id, series_id) = 1))
);

-- statement

CREATE SEQUENCE __studio__.notes_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.notes_id_seq OWNED BY __studio__.notes.id;

-- statement

CREATE TABLE __studio__.notification_deliveries (
    id bigint NOT NULL,
    rule_id bigint,
    event_id bigint,
    status character varying(255) NOT NULL,
    provider_id character varying(255),
    due_at timestamp without time zone NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    system_purpose character varying(255),
    system_key character varying(255),
    email_payload bytea,
    email_expires_at timestamp without time zone,
    email_guard jsonb,
    email_attempts integer DEFAULT 0 NOT NULL,
    email_result character varying(255),
    email_recipient character varying(255),
    email_template_version character varying(255),
    email_postbox_id character varying(255),
    recipient_version character varying(255),
    recipient_hint character varying(255),
    CONSTRAINT notification_delivery_source CHECK ((((rule_id IS NOT NULL) AND (event_id IS NOT NULL) AND (system_purpose IS NULL) AND (system_key IS NULL)) OR ((rule_id IS NULL) AND (event_id IS NULL) AND (system_purpose IS NOT NULL) AND (system_key IS NOT NULL))))
);

-- statement

CREATE SEQUENCE __studio__.notification_deliveries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.notification_deliveries_id_seq OWNED BY __studio__.notification_deliveries.id;

-- statement

CREATE TABLE __studio__.notification_rules (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    event character varying(255) NOT NULL,
    channel character varying(255) NOT NULL,
    enabled boolean NOT NULL,
    lead_minutes integer NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.notification_rules_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.notification_rules_id_seq OWNED BY __studio__.notification_rules.id;

-- statement

CREATE TABLE __studio__.offerings (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    service_id bigint NOT NULL,
    price_minor bigint NOT NULL,
    currency character varying(255) DEFAULT 'RUB'::character varying NOT NULL,
    public boolean DEFAULT false NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    duration_minutes integer,
    inherits_price boolean DEFAULT false NOT NULL,
    CONSTRAINT offering_positive_duration CHECK ((duration_minutes > 0)),
    CONSTRAINT offering_price CHECK (((price_minor >= 0) AND ((currency)::text ~ '^[A-Z]{3}$'::text)))
);

-- statement

CREATE SEQUENCE __studio__.offerings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.offerings_id_seq OWNED BY __studio__.offerings.id;

-- statement

CREATE TABLE __studio__.online_booking_hours (
    id bigint NOT NULL,
    branch_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    day date NOT NULL,
    minutes integer[] NOT NULL,
    from_minute integer DEFAULT 0 NOT NULL,
    to_minute integer DEFAULT 1440 NOT NULL,
    CONSTRAINT valid_online_booking_window CHECK (((from_minute >= 0) AND (to_minute <= 1440) AND (from_minute < to_minute)))
);

-- statement

CREATE SEQUENCE __studio__.online_booking_hours_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.online_booking_hours_id_seq OWNED BY __studio__.online_booking_hours.id;

-- statement

CREATE TABLE __studio__.pass_entries (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    pass_id bigint NOT NULL,
    booking_id bigint,
    actor_id bigint,
    operation character varying(255) NOT NULL,
    delta bigint NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.pass_entries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.pass_entries_id_seq OWNED BY __studio__.pass_entries.id;

-- statement

CREATE TABLE __studio__.pass_visits (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    pass_id bigint NOT NULL,
    booking_id bigint NOT NULL,
    status character varying(255) NOT NULL,
    policy jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT pass_visits_shape CHECK (((status)::text = ANY ((ARRAY['reserved'::character varying, 'spent'::character varying, 'restored'::character varying])::text[])))
);

-- statement

CREATE SEQUENCE __studio__.pass_visits_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.pass_visits_id_seq OWNED BY __studio__.pass_visits.id;

-- statement

CREATE TABLE __studio__.payment_attempts (
    id bigint NOT NULL,
    dispatched_at timestamp without time zone,
    organization_id bigint NOT NULL,
    store_id bigint,
    customer_id bigint NOT NULL,
    actor_id bigint,
    reference uuid NOT NULL,
    status character varying(255) NOT NULL,
    kind character varying(255) NOT NULL,
    amount_minor bigint NOT NULL,
    currency character varying(255) NOT NULL,
    external_id character varying(255),
    checkout_url text,
    expires_at timestamp without time zone,
    release_at timestamp without time zone,
    released_at timestamp without time zone,
    return_url character varying(255),
    package_terms jsonb,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT payment_attempts_shape CHECK ((((status)::text = ANY ((ARRAY['pending'::character varying, 'succeeded'::character varying, 'canceled'::character varying, 'review'::character varying])::text[])) AND ((kind)::text = ANY ((ARRAY['reserve'::character varying, 'link'::character varying, 'cash'::character varying, 'package'::character varying])::text[])) AND (amount_minor > 0)))
);

-- statement

CREATE SEQUENCE __studio__.payment_attempts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payment_attempts_id_seq OWNED BY __studio__.payment_attempts.id;

-- statement

CREATE TABLE __studio__.payment_decisions (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    share_id bigint NOT NULL,
    booking_id bigint NOT NULL,
    actor_id bigint,
    initiative character varying(255) NOT NULL,
    status character varying(255) NOT NULL,
    suggested_minor bigint NOT NULL,
    approved_minor bigint,
    reason character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT payment_decisions_shape CHECK ((((initiative)::text = ANY ((ARRAY['studio'::character varying, 'customer'::character varying, 'no_show'::character varying])::text[])) AND ((status)::text = ANY ((ARRAY['automatic'::character varying, 'review'::character varying, 'approved'::character varying, 'superseded'::character varying])::text[])) AND (suggested_minor >= 0) AND (approved_minor >= 0)))
);

-- statement

CREATE SEQUENCE __studio__.payment_decisions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payment_decisions_id_seq OWNED BY __studio__.payment_decisions.id;

-- statement

CREATE TABLE __studio__.payment_policies (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    service_id bigint NOT NULL,
    store_id bigint NOT NULL,
    late_refund_percent bigint NOT NULL,
    no_show_refund_percent bigint NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT payment_refund_percentages CHECK ((((late_refund_percent >= 0) AND (late_refund_percent <= 100)) AND ((no_show_refund_percent >= 0) AND (no_show_refund_percent <= 100))))
);

-- statement

CREATE SEQUENCE __studio__.payment_policies_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payment_policies_id_seq OWNED BY __studio__.payment_policies.id;

-- statement

CREATE TABLE __studio__.payment_receipts (
    id bigint NOT NULL,
    dispatched_at timestamp without time zone,
    organization_id bigint NOT NULL,
    attempt_id bigint NOT NULL,
    refund_id bigint,
    share_id bigint,
    reference uuid NOT NULL,
    kind character varying(255) NOT NULL,
    status character varying(255) NOT NULL,
    external_id character varying(255),
    amount_minor bigint NOT NULL,
    payload jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT payment_receipts_shape CHECK ((((kind)::text = ANY ((ARRAY['advance'::character varying, 'settlement'::character varying, 'refund'::character varying])::text[])) AND ((status)::text = ANY ((ARRAY['pending'::character varying, 'succeeded'::character varying, 'canceled'::character varying, 'review'::character varying])::text[])) AND (amount_minor > 0)))
);

-- statement

CREATE SEQUENCE __studio__.payment_receipts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payment_receipts_id_seq OWNED BY __studio__.payment_receipts.id;

-- statement

CREATE TABLE __studio__.payment_refunds (
    id bigint NOT NULL,
    dispatched_at timestamp without time zone,
    organization_id bigint NOT NULL,
    attempt_id bigint NOT NULL,
    share_id bigint,
    actor_id bigint,
    reference uuid NOT NULL,
    status character varying(255) NOT NULL,
    amount_minor bigint NOT NULL,
    external_id character varying(255),
    operation character varying(255) NOT NULL,
    reason character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT payment_refunds_shape CHECK ((((status)::text = ANY ((ARRAY['pending'::character varying, 'succeeded'::character varying, 'canceled'::character varying, 'review'::character varying])::text[])) AND (amount_minor > 0)))
);

-- statement

CREATE SEQUENCE __studio__.payment_refunds_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payment_refunds_id_seq OWNED BY __studio__.payment_refunds.id;

-- statement

CREATE TABLE __studio__.payment_shares (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    attempt_id bigint NOT NULL,
    booking_id bigint NOT NULL,
    amount_minor bigint NOT NULL,
    policy jsonb NOT NULL,
    active boolean NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT payment_shares_shape CHECK ((amount_minor >= 0))
);

-- statement

CREATE SEQUENCE __studio__.payment_shares_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payment_shares_id_seq OWNED BY __studio__.payment_shares.id;

-- statement

CREATE TABLE __studio__.payment_stores (
    id bigint NOT NULL,
    webhook_token uuid NOT NULL,
    organization_id bigint NOT NULL,
    provider character varying(255) NOT NULL,
    account_ref character varying(255) NOT NULL,
    secret_ref text,
    mode character varying(255) NOT NULL,
    active boolean NOT NULL,
    receipt_settings jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    encrypted_key bytea,
    CONSTRAINT payment_store_credential CHECK ((num_nonnulls(secret_ref, encrypted_key) = 1)),
    CONSTRAINT payment_stores_shape CHECK (((mode)::text = ANY ((ARRAY['test'::character varying, 'live'::character varying])::text[])))
);

-- statement

CREATE SEQUENCE __studio__.payment_stores_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payment_stores_id_seq OWNED BY __studio__.payment_stores.id;

-- statement

CREATE TABLE __studio__.payroll_rules (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    name character varying(255) NOT NULL,
    starts_on date NOT NULL,
    ends_on date,
    description text,
    inserted_at timestamp without time zone NOT NULL,
    CONSTRAINT payroll_rule_dates CHECK ((ends_on >= starts_on))
);

-- statement

CREATE SEQUENCE __studio__.payroll_rules_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payroll_rules_id_seq OWNED BY __studio__.payroll_rules.id;

-- statement

CREATE TABLE __studio__.payroll_statements (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    actor_id bigint NOT NULL,
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    revision integer NOT NULL,
    rule_version integer NOT NULL,
    base_minor bigint NOT NULL,
    total_minor bigint NOT NULL,
    currency character varying(255) NOT NULL,
    adjustments jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.payroll_statements_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.payroll_statements_id_seq OWNED BY __studio__.payroll_statements.id;

-- statement

CREATE TABLE __studio__.performer_branches (
    organization_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    active boolean DEFAULT true NOT NULL
);

-- statement

CREATE TABLE __studio__.performer_occupancies (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    starts_at timestamp without time zone NOT NULL,
    ends_at timestamp without time zone NOT NULL,
    active boolean DEFAULT true NOT NULL,
    CONSTRAINT occupancy_interval CHECK ((starts_at < ends_at))
);

-- statement

CREATE SEQUENCE __studio__.performer_occupancies_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.performer_occupancies_id_seq OWNED BY __studio__.performer_occupancies.id;

-- statement

CREATE TABLE __studio__.performers (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    account_id bigint,
    name character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    "position" character varying(255),
    specialization character varying(255),
    photo_data text,
    dismissed boolean DEFAULT false NOT NULL,
    archived boolean DEFAULT false NOT NULL,
    public_description text,
    thumbnail_data text,
    dismissed_at timestamp without time zone
);

-- statement

CREATE SEQUENCE __studio__.performers_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.performers_id_seq OWNED BY __studio__.performers.id;

-- statement

CREATE TABLE __studio__.promotions (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    owner_branch_id bigint,
    branch_ids bigint[] DEFAULT ARRAY[]::bigint[] NOT NULL,
    name text NOT NULL,
    percent integer NOT NULL,
    active boolean DEFAULT true NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.promotions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.promotions_id_seq OWNED BY __studio__.promotions.id;

-- statement

CREATE SEQUENCE __studio__.public_catalog_revision_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

CREATE TABLE __studio__.public_catalog_revisions (
    organization_id bigint NOT NULL,
    revision bigint NOT NULL
);

-- statement

CREATE TABLE __studio__.publication_versions (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    content jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    draft_revision bigint,
    release_key character varying(255),
    release_actor_id bigint,
    release_url text,
    form_id bigint NOT NULL,
    number bigint NOT NULL,
    schema_version integer DEFAULT 1 NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.publication_versions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.publication_versions_id_seq OWNED BY __studio__.publication_versions.id;

-- statement

CREATE TABLE __studio__.publications (
    organization_id bigint NOT NULL,
    draft jsonb NOT NULL,
    version_id bigint,
    revision bigint DEFAULT 1 NOT NULL,
    ready_revision bigint,
    ready_by bigint,
    ready_at timestamp without time zone,
    ready_source character varying(255),
    ready_reason text,
    draft_by bigint,
    draft_at timestamp without time zone,
    id bigint NOT NULL,
    slug character varying(63) DEFAULT 'form'::character varying NOT NULL,
    name character varying(120) DEFAULT 'Основная форма'::character varying NOT NULL,
    legacy boolean DEFAULT true NOT NULL,
    archived_at timestamp(6) without time zone,
    schema_version integer DEFAULT 1 NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.publications_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.publications_id_seq OWNED BY __studio__.publications.id;

-- statement

CREATE TABLE __studio__.schedule_rules (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    kind character varying(255) NOT NULL,
    day date,
    weekday integer,
    starts_at time(0) without time zone,
    ends_at time(0) without time zone,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    source_rule_id bigint,
    CONSTRAINT schedule_rule_shape CHECK (((num_nonnulls(day, weekday) = 1) AND ((weekday IS NULL) OR ((weekday >= 1) AND (weekday <= 7))) AND ((((kind)::text = ANY ((ARRAY['shift'::character varying, 'break'::character varying])::text[])) AND (starts_at IS NOT NULL) AND (ends_at IS NOT NULL) AND (source_rule_id IS NULL)) OR (((kind)::text = 'closed'::text) AND (starts_at IS NULL) AND (ends_at IS NULL) AND (source_rule_id IS NULL)) OR (((kind)::text = 'skip_break'::text) AND (day IS NOT NULL) AND (starts_at IS NULL) AND (ends_at IS NULL) AND (source_rule_id IS NOT NULL)))))
);

-- statement

CREATE SEQUENCE __studio__.schedule_rules_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.schedule_rules_id_seq OWNED BY __studio__.schedule_rules.id;

-- statement

CREATE TABLE __studio__.service_branches (
    organization_id bigint NOT NULL,
    service_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    active boolean DEFAULT true NOT NULL,
    visible boolean DEFAULT true NOT NULL
);

-- statement

CREATE TABLE __studio__.service_categories (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    name character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    "position" integer,
    owner_branch_id bigint,
    branch_ids bigint[] DEFAULT ARRAY[]::bigint[] NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.service_categories_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.service_categories_id_seq OWNED BY __studio__.service_categories.id;

-- statement

CREATE TABLE __studio__.services (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    category_id bigint,
    name character varying(255) NOT NULL,
    duration_minutes integer NOT NULL,
    buffer_before_minutes integer DEFAULT 0 NOT NULL,
    buffer_after_minutes integer DEFAULT 0 NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    public_description text,
    public_name_en character varying(160),
    owner_branch_id bigint,
    photo_data text,
    public_name character varying(160),
    public_description_html text,
    service_type character varying(255) DEFAULT 'individual'::character varying NOT NULL,
    capacity integer,
    price_min_minor bigint DEFAULT 0 NOT NULL,
    price_max_minor bigint,
    trial_enabled boolean DEFAULT false NOT NULL,
    trial_price_minor bigint,
    prepayment_required boolean DEFAULT false NOT NULL,
    pass_required boolean DEFAULT false NOT NULL,
    auto_redeem boolean DEFAULT false NOT NULL,
    receipt_name character varying(160),
    reminder_interval character varying(4),
    CONSTRAINT service_duration CHECK (((duration_minutes > 0) AND (buffer_before_minutes >= 0) AND (buffer_after_minutes >= 0))),
    CONSTRAINT service_price_range CHECK (((price_min_minor >= 0) AND ((price_max_minor IS NULL) OR (price_max_minor >= price_min_minor)))),
    CONSTRAINT service_seating CHECK (((((service_type)::text = 'group'::text) AND (capacity IS NOT NULL) AND (capacity > 0)) OR (((service_type)::text = 'individual'::text) AND (capacity IS NULL)))),
    CONSTRAINT service_trial_price CHECK (((trial_enabled AND (trial_price_minor IS NOT NULL) AND (trial_price_minor >= 0)) OR ((NOT trial_enabled) AND (trial_price_minor IS NULL))))
);

-- statement

CREATE SEQUENCE __studio__.services_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.services_id_seq OWNED BY __studio__.services.id;

-- statement

CREATE TABLE __studio__.shift_cancellation_items (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    cancellation_id bigint NOT NULL,
    booking_id bigint,
    session_id bigint,
    status character varying(255) NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT shift_cancellation_items_shape CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'done'::character varying])::text[]))),
    CONSTRAINT shift_item_target CHECK ((num_nonnulls(booking_id, session_id) = 1))
);

-- statement

CREATE SEQUENCE __studio__.shift_cancellation_items_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.shift_cancellation_items_id_seq OWNED BY __studio__.shift_cancellation_items.id;

-- statement

CREATE TABLE __studio__.shift_cancellations (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    performer_id bigint NOT NULL,
    actor_id bigint NOT NULL,
    day date NOT NULL,
    digest character varying(255) NOT NULL,
    summary jsonb NOT NULL,
    status character varying(255) NOT NULL,
    expires_at timestamp without time zone NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    session_id bigint,
    reason text,
    CONSTRAINT shift_cancellations_shape CHECK (((status)::text = ANY ((ARRAY['preview'::character varying, 'running'::character varying, 'done'::character varying])::text[])))
);

-- statement

CREATE SEQUENCE __studio__.shift_cancellations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.shift_cancellations_id_seq OWNED BY __studio__.shift_cancellations.id;

-- statement

CREATE TABLE __studio__.staff_personnel (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    performer_id bigint,
    membership_id bigint,
    first_name character varying(255),
    last_name character varying(255),
    middle_name character varying(255),
    hired_on date,
    permit_expires_on date,
    phone character varying(255),
    citizenship character varying(255),
    gender character varying(255) DEFAULT 'unknown'::character varying NOT NULL,
    passport text,
    tax_id character varying(255),
    insurance_number character varying(255),
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    CONSTRAINT one_staff_target CHECK ((num_nonnulls(performer_id, membership_id) = 1))
);

-- statement

CREATE SEQUENCE __studio__.staff_personnel_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.staff_personnel_id_seq OWNED BY __studio__.staff_personnel.id;

-- statement

CREATE TABLE __studio__.undo_receipts (
    id bigint NOT NULL,
    token_digest bytea NOT NULL,
    organization_id bigint NOT NULL,
    actor_id bigint NOT NULL,
    kind character varying(255) NOT NULL,
    subject_id bigint NOT NULL,
    before jsonb,
    after jsonb NOT NULL,
    expires_at timestamp without time zone NOT NULL,
    used_at timestamp without time zone,
    inserted_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.undo_receipts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.undo_receipts_id_seq OWNED BY __studio__.undo_receipts.id;

-- statement

CREATE TABLE __studio__.visit_passes (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    customer_id bigint NOT NULL,
    actor_id bigint,
    attempt_id bigint,
    service_id bigint,
    total bigint NOT NULL,
    available bigint NOT NULL,
    expires_at timestamp without time zone,
    late_restore boolean NOT NULL,
    no_show_restore boolean NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL,
    renewed_from_id bigint,
    branch_ids bigint[],
    CONSTRAINT pass_balance CHECK ((available <= total)),
    CONSTRAINT visit_passes_shape CHECK (((total > 0) AND (available >= 0)))
);

-- statement

CREATE SEQUENCE __studio__.visit_passes_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.visit_passes_id_seq OWNED BY __studio__.visit_passes.id;

-- statement

CREATE TABLE __studio__.wait_entries (
    id bigint NOT NULL,
    organization_id bigint NOT NULL,
    customer_id bigint NOT NULL,
    branch_id bigint NOT NULL,
    service_id bigint NOT NULL,
    performer_id bigint,
    from_date date NOT NULL,
    to_date date NOT NULL,
    closed_at timestamp without time zone,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- statement

CREATE SEQUENCE __studio__.wait_entries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.wait_entries_id_seq OWNED BY __studio__.wait_entries.id;

-- statement

CREATE TABLE __studio__.wait_invitations (
    id bigint NOT NULL,
    entry_id bigint NOT NULL,
    token_hash bytea NOT NULL,
    performer_id bigint NOT NULL,
    starts_at timestamp without time zone NOT NULL,
    delivery_status character varying(255),
    requested_at timestamp without time zone,
    recipient_digest bytea,
    recipient_hint character varying(255),
    provider_id character varying(255)
);

-- statement

CREATE SEQUENCE __studio__.wait_invitations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- statement

ALTER SEQUENCE __studio__.wait_invitations_id_seq OWNED BY __studio__.wait_invitations.id;

-- statement

ALTER TABLE ONLY __studio__.analytics_connections ALTER COLUMN id SET DEFAULT nextval('__studio__.analytics_connections_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.analytics_deliveries ALTER COLUMN id SET DEFAULT nextval('__studio__.analytics_deliveries_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.audit_events ALTER COLUMN id SET DEFAULT nextval('__studio__.audit_events_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.availability_days ALTER COLUMN id SET DEFAULT nextval('__studio__.availability_days_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.benefit_types ALTER COLUMN id SET DEFAULT nextval('__studio__.benefit_types_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.booking_categories ALTER COLUMN id SET DEFAULT nextval('__studio__.booking_categories_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.booking_events ALTER COLUMN id SET DEFAULT nextval('__studio__.booking_events_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.booking_reservations ALTER COLUMN id SET DEFAULT nextval('__studio__.booking_reservations_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.booking_series_templates ALTER COLUMN id SET DEFAULT nextval('__studio__.booking_series_templates_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.bookings ALTER COLUMN id SET DEFAULT nextval('__studio__.bookings_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.branches ALTER COLUMN id SET DEFAULT nextval('__studio__.branches_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.calendar_links ALTER COLUMN id SET DEFAULT nextval('__studio__.calendar_links_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.campaign_recipients ALTER COLUMN id SET DEFAULT nextval('__studio__.campaign_recipients_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.campaigns ALTER COLUMN id SET DEFAULT nextval('__studio__.campaigns_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.cash_entries ALTER COLUMN id SET DEFAULT nextval('__studio__.cash_entries_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.certificate_entries ALTER COLUMN id SET DEFAULT nextval('__studio__.certificate_entries_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.class_series ALTER COLUMN id SET DEFAULT nextval('__studio__.class_series_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.class_sessions ALTER COLUMN id SET DEFAULT nextval('__studio__.class_sessions_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.client_attempts ALTER COLUMN id SET DEFAULT nextval('__studio__.client_attempts_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.client_credentials ALTER COLUMN id SET DEFAULT nextval('__studio__.client_credentials_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.client_flows ALTER COLUMN id SET DEFAULT nextval('__studio__.client_flows_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.customer_bonus_entries ALTER COLUMN id SET DEFAULT nextval('__studio__.customer_bonus_entries_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.customer_categories ALTER COLUMN id SET DEFAULT nextval('__studio__.customer_categories_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.customer_consents ALTER COLUMN id SET DEFAULT nextval('__studio__.customer_consents_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.customer_discounts ALTER COLUMN id SET DEFAULT nextval('__studio__.customer_discounts_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.customer_segments ALTER COLUMN id SET DEFAULT nextval('__studio__.customer_segments_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.customers ALTER COLUMN id SET DEFAULT nextval('__studio__.customers_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.data_exchange_files ALTER COLUMN id SET DEFAULT nextval('__studio__.data_exchange_files_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.direct_costs ALTER COLUMN id SET DEFAULT nextval('__studio__.direct_costs_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.direct_imports ALTER COLUMN id SET DEFAULT nextval('__studio__.direct_imports_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.email_audit_events ALTER COLUMN id SET DEFAULT nextval('__studio__.email_audit_events_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.email_delivery_transitions ALTER COLUMN id SET DEFAULT nextval('__studio__.email_delivery_transitions_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.gift_certificates ALTER COLUMN id SET DEFAULT nextval('__studio__.gift_certificates_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.notes ALTER COLUMN id SET DEFAULT nextval('__studio__.notes_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.notification_deliveries ALTER COLUMN id SET DEFAULT nextval('__studio__.notification_deliveries_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.notification_rules ALTER COLUMN id SET DEFAULT nextval('__studio__.notification_rules_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.offerings ALTER COLUMN id SET DEFAULT nextval('__studio__.offerings_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.online_booking_hours ALTER COLUMN id SET DEFAULT nextval('__studio__.online_booking_hours_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.pass_entries ALTER COLUMN id SET DEFAULT nextval('__studio__.pass_entries_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.pass_visits ALTER COLUMN id SET DEFAULT nextval('__studio__.pass_visits_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payment_attempts ALTER COLUMN id SET DEFAULT nextval('__studio__.payment_attempts_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payment_decisions ALTER COLUMN id SET DEFAULT nextval('__studio__.payment_decisions_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payment_policies ALTER COLUMN id SET DEFAULT nextval('__studio__.payment_policies_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payment_receipts ALTER COLUMN id SET DEFAULT nextval('__studio__.payment_receipts_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payment_refunds ALTER COLUMN id SET DEFAULT nextval('__studio__.payment_refunds_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payment_shares ALTER COLUMN id SET DEFAULT nextval('__studio__.payment_shares_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payment_stores ALTER COLUMN id SET DEFAULT nextval('__studio__.payment_stores_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payroll_rules ALTER COLUMN id SET DEFAULT nextval('__studio__.payroll_rules_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.payroll_statements ALTER COLUMN id SET DEFAULT nextval('__studio__.payroll_statements_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.performer_occupancies ALTER COLUMN id SET DEFAULT nextval('__studio__.performer_occupancies_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.performers ALTER COLUMN id SET DEFAULT nextval('__studio__.performers_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.promotions ALTER COLUMN id SET DEFAULT nextval('__studio__.promotions_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.publication_versions ALTER COLUMN id SET DEFAULT nextval('__studio__.publication_versions_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.publications ALTER COLUMN id SET DEFAULT nextval('__studio__.publications_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.schedule_rules ALTER COLUMN id SET DEFAULT nextval('__studio__.schedule_rules_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.service_categories ALTER COLUMN id SET DEFAULT nextval('__studio__.service_categories_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.services ALTER COLUMN id SET DEFAULT nextval('__studio__.services_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellation_items ALTER COLUMN id SET DEFAULT nextval('__studio__.shift_cancellation_items_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellations ALTER COLUMN id SET DEFAULT nextval('__studio__.shift_cancellations_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.staff_personnel ALTER COLUMN id SET DEFAULT nextval('__studio__.staff_personnel_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.undo_receipts ALTER COLUMN id SET DEFAULT nextval('__studio__.undo_receipts_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.visit_passes ALTER COLUMN id SET DEFAULT nextval('__studio__.visit_passes_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.wait_entries ALTER COLUMN id SET DEFAULT nextval('__studio__.wait_entries_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.wait_invitations ALTER COLUMN id SET DEFAULT nextval('__studio__.wait_invitations_id_seq'::regclass);

-- statement

ALTER TABLE ONLY __studio__.analytics_connections
    ADD CONSTRAINT analytics_connections_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.analytics_deliveries
    ADD CONSTRAINT analytics_deliveries_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.audit_events
    ADD CONSTRAINT audit_events_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.availability_days
    ADD CONSTRAINT availability_days_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.benefit_types
    ADD CONSTRAINT benefit_types_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.booking_attributions
    ADD CONSTRAINT booking_attributions_pkey PRIMARY KEY (booking_id);

-- statement

ALTER TABLE ONLY __studio__.booking_categories
    ADD CONSTRAINT booking_categories_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.booking_commands
    ADD CONSTRAINT booking_commands_pkey PRIMARY KEY (organization_id, operation, key);

-- statement

ALTER TABLE ONLY __studio__.booking_events
    ADD CONSTRAINT booking_events_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.booking_funnel_events
    ADD CONSTRAINT booking_funnel_events_pkey PRIMARY KEY (form_id, version_id, journey, step);

-- statement

ALTER TABLE ONLY __studio__.booking_media
    ADD CONSTRAINT booking_media_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.booking_reservations
    ADD CONSTRAINT booking_reservations_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.booking_series_templates
    ADD CONSTRAINT booking_series_templates_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.branch_category_settings
    ADD CONSTRAINT branch_category_settings_pkey PRIMARY KEY (organization_id, branch_id, category_id);

-- statement

ALTER TABLE ONLY __studio__.branch_overview_layouts
    ADD CONSTRAINT branch_overview_layouts_pkey PRIMARY KEY (account_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.branch_panel_preferences
    ADD CONSTRAINT branch_panel_preferences_pkey PRIMARY KEY (account_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.branches
    ADD CONSTRAINT branches_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.calendar_links
    ADD CONSTRAINT calendar_links_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.campaign_recipients
    ADD CONSTRAINT campaign_recipients_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.campaigns
    ADD CONSTRAINT campaigns_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.cash_entries
    ADD CONSTRAINT cash_entries_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.certificate_entries
    ADD CONSTRAINT certificate_entries_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.class_series
    ADD CONSTRAINT class_series_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.class_sessions
    ADD CONSTRAINT class_sessions_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.client_attempts
    ADD CONSTRAINT client_attempts_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.client_credentials
    ADD CONSTRAINT client_credentials_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.client_email_changes
    ADD CONSTRAINT client_email_changes_pkey PRIMARY KEY (flow_id);

-- statement

ALTER TABLE ONLY __studio__.client_flows
    ADD CONSTRAINT client_flows_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.customer_bonus_entries
    ADD CONSTRAINT customer_bonus_entries_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.customer_categories
    ADD CONSTRAINT customer_categories_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.customer_consents
    ADD CONSTRAINT customer_consents_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.customer_discounts
    ADD CONSTRAINT customer_discounts_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.customer_email_contacts
    ADD CONSTRAINT customer_email_contacts_pkey PRIMARY KEY (customer_id);

-- statement

ALTER TABLE ONLY __studio__.customer_segments
    ADD CONSTRAINT customer_segments_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.customers
    ADD CONSTRAINT customers_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.dashboard_layouts
    ADD CONSTRAINT dashboard_layouts_pkey PRIMARY KEY (account_id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.data_exchange_files
    ADD CONSTRAINT data_exchange_files_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.direct_costs
    ADD CONSTRAINT direct_costs_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.direct_imports
    ADD CONSTRAINT direct_imports_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.email_audit_events
    ADD CONSTRAINT email_audit_events_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.email_challenges
    ADD CONSTRAINT email_challenges_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.email_contact_drafts
    ADD CONSTRAINT email_contact_drafts_pkey PRIMARY KEY (flow_id);

-- statement

ALTER TABLE ONLY __studio__.email_delivery_transitions
    ADD CONSTRAINT email_delivery_transitions_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.gift_certificates
    ADD CONSTRAINT gift_certificates_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.invitation_branches
    ADD CONSTRAINT invitation_branches_pkey PRIMARY KEY (organization_id, invitation_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.membership_branches
    ADD CONSTRAINT membership_branches_pkey PRIMARY KEY (organization_id, membership_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.notification_deliveries
    ADD CONSTRAINT notification_deliveries_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.notification_rules
    ADD CONSTRAINT notification_rules_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.offerings
    ADD CONSTRAINT offerings_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.online_booking_hours
    ADD CONSTRAINT online_booking_hours_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.pass_entries
    ADD CONSTRAINT pass_entries_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.pass_visits
    ADD CONSTRAINT pass_visits_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payment_attempts
    ADD CONSTRAINT payment_attempts_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payment_decisions
    ADD CONSTRAINT payment_decisions_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payment_policies
    ADD CONSTRAINT payment_policies_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payment_receipts
    ADD CONSTRAINT payment_receipts_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payment_refunds
    ADD CONSTRAINT payment_refunds_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payment_shares
    ADD CONSTRAINT payment_shares_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payment_stores
    ADD CONSTRAINT payment_stores_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payroll_rules
    ADD CONSTRAINT payroll_rules_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.payroll_statements
    ADD CONSTRAINT payroll_statements_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.performer_branches
    ADD CONSTRAINT performer_branches_pkey PRIMARY KEY (organization_id, performer_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.performer_occupancies
    ADD CONSTRAINT performer_occupancies_no_overlap EXCLUDE USING gist (organization_id WITH =, performer_id WITH =, tsrange(starts_at, ends_at, '[)'::text) WITH &&) WHERE (active);

-- statement

ALTER TABLE ONLY __studio__.performer_occupancies
    ADD CONSTRAINT performer_occupancies_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.performers
    ADD CONSTRAINT performers_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.promotions
    ADD CONSTRAINT promotions_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.public_catalog_revisions
    ADD CONSTRAINT public_catalog_revisions_pkey PRIMARY KEY (organization_id);

-- statement

ALTER TABLE ONLY __studio__.publication_versions
    ADD CONSTRAINT publication_versions_form_id_number_key UNIQUE (form_id, number);

-- statement

ALTER TABLE ONLY __studio__.publication_versions
    ADD CONSTRAINT publication_versions_organization_id_form_id_id_key UNIQUE (organization_id, form_id, id);

-- statement

ALTER TABLE ONLY __studio__.publication_versions
    ADD CONSTRAINT publication_versions_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.publications
    ADD CONSTRAINT publications_organization_id_id_key UNIQUE (organization_id, id);

-- statement

ALTER TABLE ONLY __studio__.publications
    ADD CONSTRAINT publications_organization_id_slug_key UNIQUE (organization_id, slug);

-- statement

ALTER TABLE ONLY __studio__.publications
    ADD CONSTRAINT publications_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.schedule_rules
    ADD CONSTRAINT schedule_rules_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.service_branches
    ADD CONSTRAINT service_branches_pkey PRIMARY KEY (organization_id, service_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.service_categories
    ADD CONSTRAINT service_categories_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.services
    ADD CONSTRAINT services_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellation_items
    ADD CONSTRAINT shift_cancellation_items_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellations
    ADD CONSTRAINT shift_cancellations_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.staff_personnel
    ADD CONSTRAINT staff_personnel_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.undo_receipts
    ADD CONSTRAINT undo_receipts_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.visit_passes
    ADD CONSTRAINT visit_passes_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.wait_entries
    ADD CONSTRAINT wait_entries_pkey PRIMARY KEY (id);

-- statement

ALTER TABLE ONLY __studio__.wait_invitations
    ADD CONSTRAINT wait_invitations_pkey PRIMARY KEY (id);

-- statement

CREATE UNIQUE INDEX analytics_connections_organization_id_id_index ON __studio__.analytics_connections USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX analytics_connections_organization_id_index ON __studio__.analytics_connections USING btree (organization_id) WHERE active;

-- statement

CREATE UNIQUE INDEX analytics_deliveries_event_id_index ON __studio__.analytics_deliveries USING btree (event_id);

-- statement

CREATE INDEX audit_events_actor_id_id_index ON __studio__.audit_events USING btree (actor_id, id);

-- statement

CREATE INDEX audit_events_capture_transaction_subject_type_subject_id_index ON __studio__.audit_events USING btree (capture_transaction, subject_type, subject_id) WHERE (capture_transaction IS NOT NULL);

-- statement

CREATE INDEX audit_events_organization_id_id_index ON __studio__.audit_events USING btree (organization_id, id);

-- statement

CREATE INDEX audit_events_organization_id_subject_type_subject_id_inserted_a ON __studio__.audit_events USING btree (organization_id, subject_type, subject_id, inserted_at);

-- statement

CREATE UNIQUE INDEX availability_days_local_day_index ON __studio__.availability_days USING btree (organization_id, branch_id, performer_id, day);

-- statement

CREATE INDEX availability_days_organization_id_performer_id_day_index ON __studio__.availability_days USING btree (organization_id, performer_id, day);

-- statement

CREATE INDEX benefit_types_organization_id_kind_id_index ON __studio__.benefit_types USING btree (organization_id, kind, id);

-- statement

CREATE INDEX booking_attributions_organization_id_connection_id_campaign_ref ON __studio__.booking_attributions USING btree (organization_id, connection_id, campaign_ref);

-- statement

CREATE INDEX booking_attributions_organization_id_origin_booking_id_index ON __studio__.booking_attributions USING btree (organization_id, origin_booking_id);

-- statement

CREATE UNIQUE INDEX booking_categories_organization_id_name_index ON __studio__.booking_categories USING btree (organization_id, name);

-- statement

CREATE INDEX booking_events_organization_id_booking_id_id_index ON __studio__.booking_events USING btree (organization_id, booking_id, id);

-- statement

CREATE UNIQUE INDEX booking_events_organization_id_id_index ON __studio__.booking_events USING btree (organization_id, id);

-- statement

CREATE INDEX booking_events_organization_id_inserted_at_id_index ON __studio__.booking_events USING btree (organization_id, inserted_at, id);

-- statement

CREATE UNIQUE INDEX booking_events_refund_id_booking_id_kind_index ON __studio__.booking_events USING btree (refund_id, booking_id, kind) WHERE (refund_id IS NOT NULL);

-- statement

CREATE INDEX booking_events_refund_id_index ON __studio__.booking_events USING btree (refund_id);

-- statement

CREATE INDEX booking_funnel_events_form_id_inserted_at_index ON __studio__.booking_funnel_events USING btree (form_id, inserted_at);

-- statement

CREATE INDEX booking_media_form_id_index ON __studio__.booking_media USING btree (form_id);

-- statement

CREATE INDEX booking_media_inserted_at_index ON __studio__.booking_media USING btree (inserted_at);

-- statement

CREATE INDEX booking_reservations_branch_id_starts_at_index ON __studio__.booking_reservations USING btree (branch_id, starts_at) WHERE ((cancelled_at IS NULL) AND (converted_booking_id IS NULL));

-- statement

CREATE UNIQUE INDEX booking_reservations_occupancy_id_index ON __studio__.booking_reservations USING btree (occupancy_id);

-- statement

CREATE UNIQUE INDEX booking_series_templates_branch_id_name_index ON __studio__.booking_series_templates USING btree (branch_id, name);

-- statement

CREATE UNIQUE INDEX bookings_occupancy_id_index ON __studio__.bookings USING btree (occupancy_id);

-- statement

CREATE INDEX bookings_organization_id_branch_id_starts_at_index ON __studio__.bookings USING btree (organization_id, branch_id, starts_at);

-- statement

CREATE INDEX bookings_organization_id_customer_id_id_index ON __studio__.bookings USING btree (organization_id, customer_id, id);

-- statement

CREATE INDEX bookings_organization_id_customer_id_starts_at_index ON __studio__.bookings USING btree (organization_id, customer_id, starts_at);

-- statement

CREATE UNIQUE INDEX bookings_organization_id_id_index ON __studio__.bookings USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX bookings_rescheduled_from_id_index ON __studio__.bookings USING btree (rescheduled_from_id);

-- statement

CREATE UNIQUE INDEX bookings_session_id_customer_id_index ON __studio__.bookings USING btree (session_id, customer_id) WHERE ((status)::text = ANY ((ARRAY['confirmed'::character varying, 'completed'::character varying])::text[]));

-- statement

CREATE INDEX branch_overview_layouts_organization_id_branch_id_index ON __studio__.branch_overview_layouts USING btree (organization_id, branch_id);

-- statement

CREATE INDEX branch_panel_preferences_branch_id_index ON __studio__.branch_panel_preferences USING btree (branch_id);

-- statement

CREATE UNIQUE INDEX branches_organization_id_id_index ON __studio__.branches USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX branches_organization_id_index ON __studio__.branches USING btree (organization_id) WHERE "default";

-- statement

CREATE UNIQUE INDEX calendar_links_organization_id_account_id_index ON __studio__.calendar_links USING btree (organization_id, account_id);

-- statement

CREATE UNIQUE INDEX calendar_links_token_hash_index ON __studio__.calendar_links USING btree (token_hash);

-- statement

CREATE UNIQUE INDEX campaign_recipients_campaign_id_customer_id_index ON __studio__.campaign_recipients USING btree (campaign_id, customer_id);

-- statement

CREATE UNIQUE INDEX campaigns_organization_id_id_index ON __studio__.campaigns USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX campaigns_organization_id_request_key_index ON __studio__.campaigns USING btree (organization_id, request_key);

-- statement

CREATE INDEX cash_entries_organization_id_id_index ON __studio__.cash_entries USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX cash_entries_reference_index ON __studio__.cash_entries USING btree (reference);

-- statement

CREATE UNIQUE INDEX certificate_entries_certificate_id_operation_index ON __studio__.certificate_entries USING btree (certificate_id, operation);

-- statement

CREATE UNIQUE INDEX class_series_organization_id_branch_id_service_id_id_index ON __studio__.class_series USING btree (organization_id, branch_id, service_id, id);

-- statement

CREATE UNIQUE INDEX class_series_organization_id_id_index ON __studio__.class_series USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX class_sessions_occupancy_id_index ON __studio__.class_sessions USING btree (occupancy_id);

-- statement

CREATE UNIQUE INDEX class_sessions_organization_id_branch_id_service_id_id_index ON __studio__.class_sessions USING btree (organization_id, branch_id, service_id, id);

-- statement

CREATE INDEX class_sessions_organization_id_branch_id_starts_at_index ON __studio__.class_sessions USING btree (organization_id, branch_id, starts_at);

-- statement

CREATE UNIQUE INDEX class_sessions_organization_id_id_index ON __studio__.class_sessions USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX class_sessions_series_id_starts_at_index ON __studio__.class_sessions USING btree (series_id, starts_at);

-- statement

CREATE INDEX client_attempts_flow_id_inserted_at_index ON __studio__.client_attempts USING btree (flow_id, inserted_at);

-- statement

CREATE UNIQUE INDEX client_attempts_launch_hash_index ON __studio__.client_attempts USING btree (launch_hash);

-- statement

CREATE INDEX client_attempts_phone_inserted_at_index ON __studio__.client_attempts USING btree (phone, inserted_at);

-- statement

CREATE UNIQUE INDEX client_attempts_state_index ON __studio__.client_attempts USING btree (state);

-- statement

CREATE UNIQUE INDEX client_credentials_organization_id_provider_subject_index ON __studio__.client_credentials USING btree (organization_id, provider, subject);

-- statement

CREATE INDEX client_flows_expires_at_index ON __studio__.client_flows USING btree (expires_at);

-- statement

CREATE INDEX client_flows_organization_id_index ON __studio__.client_flows USING btree (organization_id);

-- statement

CREATE UNIQUE INDEX client_flows_token_hash_index ON __studio__.client_flows USING btree (token_hash);

-- statement

CREATE UNIQUE INDEX customer_bonus_entries_organization_id_booking_id_index ON __studio__.customer_bonus_entries USING btree (organization_id, booking_id);

-- statement

CREATE INDEX customer_bonus_entries_organization_id_customer_id_index ON __studio__.customer_bonus_entries USING btree (organization_id, customer_id);

-- statement

CREATE UNIQUE INDEX customer_categories_organization_id_id_index ON __studio__.customer_categories USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX customer_categories_organization_id_name_index ON __studio__.customer_categories USING btree (organization_id, name);

-- statement

CREATE INDEX customer_consents_organization_id_customer_id_purpose_id_index ON __studio__.customer_consents USING btree (organization_id, customer_id, purpose, id);

-- statement

CREATE UNIQUE INDEX customer_discounts_organization_id_customer_id_service_id_name_ ON __studio__.customer_discounts USING btree (organization_id, customer_id, service_id, name);

-- statement

CREATE UNIQUE INDEX customer_segments_organization_id_id_index ON __studio__.customer_segments USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX customer_segments_organization_id_name_index ON __studio__.customer_segments USING btree (organization_id, name);

-- statement

CREATE UNIQUE INDEX customers_organization_id_account_id_index ON __studio__.customers USING btree (organization_id, account_id);

-- statement

CREATE INDEX customers_organization_id_branch_id_id_index ON __studio__.customers USING btree (organization_id, branch_id, id);

-- statement

CREATE INDEX customers_organization_id_branch_id_index ON __studio__.customers USING btree (organization_id, branch_id);

-- statement

CREATE INDEX customers_organization_id_category_id_stage_index ON __studio__.customers USING btree (organization_id, category_id, stage);

-- statement

CREATE UNIQUE INDEX customers_organization_id_id_index ON __studio__.customers USING btree (organization_id, id);

-- statement

CREATE INDEX customers_organization_id_phone_index ON __studio__.customers USING btree (organization_id, phone);

-- statement

CREATE INDEX dashboard_layouts_organization_id_index ON __studio__.dashboard_layouts USING btree (organization_id);

-- statement

CREATE UNIQUE INDEX data_exchange_import_keys ON __studio__.data_exchange_files USING btree (organization_id, branch_id, operation, kind, fingerprint);

-- statement

CREATE UNIQUE INDEX direct_costs_connection_id_day_campaign_ref_index ON __studio__.direct_costs USING btree (connection_id, day, campaign_ref);

-- statement

CREATE INDEX email_audit_events_operation_id_index ON __studio__.email_audit_events USING btree (operation_id);

-- statement

CREATE INDEX email_challenges_address_key_inserted_at_index ON __studio__.email_challenges USING btree (address_key, inserted_at);

-- statement

CREATE INDEX email_challenges_flow_id_inserted_at_index ON __studio__.email_challenges USING btree (flow_id, inserted_at);

-- statement

CREATE INDEX email_challenges_ip_key_inserted_at_index ON __studio__.email_challenges USING btree (ip_key, inserted_at);

-- statement

CREATE INDEX email_challenges_organization_id_inserted_at_index ON __studio__.email_challenges USING btree (organization_id, inserted_at);

-- statement

CREATE INDEX email_delivery_transitions_delivery_id_id_index ON __studio__.email_delivery_transitions USING btree (delivery_id, id);

-- statement

CREATE UNIQUE INDEX gift_certificates_organization_id_id_index ON __studio__.gift_certificates USING btree (organization_id, id);

-- statement

CREATE INDEX notes_organization_id_booking_id_id_index ON __studio__.notes USING btree (organization_id, booking_id, id);

-- statement

CREATE INDEX notes_organization_id_branch_id_id_index ON __studio__.notes USING btree (organization_id, branch_id, id);

-- statement

CREATE INDEX notes_organization_id_customer_id_id_index ON __studio__.notes USING btree (organization_id, customer_id, id);

-- statement

CREATE INDEX notes_organization_id_performer_id_id_index ON __studio__.notes USING btree (organization_id, performer_id, id);

-- statement

CREATE INDEX notes_organization_id_series_id_id_index ON __studio__.notes USING btree (organization_id, series_id, id);

-- statement

CREATE INDEX notes_organization_id_service_id_id_index ON __studio__.notes USING btree (organization_id, service_id, id);

-- statement

CREATE INDEX notes_organization_id_session_id_id_index ON __studio__.notes USING btree (organization_id, session_id, id);

-- statement

CREATE INDEX notification_deliveries_event_id_index ON __studio__.notification_deliveries USING btree (event_id);

-- statement

CREATE UNIQUE INDEX notification_deliveries_rule_id_event_id_index ON __studio__.notification_deliveries USING btree (rule_id, event_id);

-- statement

CREATE UNIQUE INDEX notification_deliveries_system_purpose_system_key_index ON __studio__.notification_deliveries USING btree (system_purpose, system_key) WHERE (system_purpose IS NOT NULL);

-- statement

CREATE UNIQUE INDEX notification_rules_organization_id_event_channel_index ON __studio__.notification_rules USING btree (organization_id, event, channel);

-- statement

CREATE UNIQUE INDEX offerings_local_price_index ON __studio__.offerings USING btree (organization_id, branch_id, performer_id, service_id);

-- statement

CREATE UNIQUE INDEX online_booking_hours_branch_id_performer_id_day_index ON __studio__.online_booking_hours USING btree (branch_id, performer_id, day);

-- statement

CREATE UNIQUE INDEX pass_entries_pass_id_operation_index ON __studio__.pass_entries USING btree (pass_id, operation);

-- statement

CREATE UNIQUE INDEX pass_visits_booking_id_index ON __studio__.pass_visits USING btree (booking_id);

-- statement

CREATE UNIQUE INDEX pass_visits_organization_id_id_index ON __studio__.pass_visits USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX payment_attempts_organization_id_id_index ON __studio__.payment_attempts USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX payment_attempts_reference_index ON __studio__.payment_attempts USING btree (reference);

-- statement

CREATE INDEX payment_attempts_status_id_index ON __studio__.payment_attempts USING btree (status, id) WHERE ((status)::text = ANY ((ARRAY['pending'::character varying, 'review'::character varying])::text[]));

-- statement

CREATE UNIQUE INDEX payment_attempts_store_id_external_id_index ON __studio__.payment_attempts USING btree (store_id, external_id);

-- statement

CREATE UNIQUE INDEX payment_decisions_organization_id_id_index ON __studio__.payment_decisions USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX payment_decisions_share_id_index ON __studio__.payment_decisions USING btree (share_id);

-- statement

CREATE UNIQUE INDEX payment_policies_organization_id_service_id_index ON __studio__.payment_policies USING btree (organization_id, service_id);

-- statement

CREATE UNIQUE INDEX payment_receipts_organization_id_external_id_index ON __studio__.payment_receipts USING btree (organization_id, external_id);

-- statement

CREATE UNIQUE INDEX payment_receipts_organization_id_id_index ON __studio__.payment_receipts USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX payment_receipts_reference_index ON __studio__.payment_receipts USING btree (reference);

-- statement

CREATE UNIQUE INDEX payment_refunds_attempt_id_external_id_index ON __studio__.payment_refunds USING btree (attempt_id, external_id);

-- statement

CREATE UNIQUE INDEX payment_refunds_attempt_id_operation_index ON __studio__.payment_refunds USING btree (attempt_id, operation);

-- statement

CREATE UNIQUE INDEX payment_refunds_organization_id_id_index ON __studio__.payment_refunds USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX payment_refunds_reference_index ON __studio__.payment_refunds USING btree (reference);

-- statement

CREATE UNIQUE INDEX payment_shares_attempt_id_booking_id_index ON __studio__.payment_shares USING btree (attempt_id, booking_id);

-- statement

CREATE UNIQUE INDEX payment_shares_booking_id_index ON __studio__.payment_shares USING btree (booking_id) WHERE active;

-- statement

CREATE INDEX payment_shares_organization_id_booking_id_index ON __studio__.payment_shares USING btree (organization_id, booking_id);

-- statement

CREATE UNIQUE INDEX payment_shares_organization_id_id_index ON __studio__.payment_shares USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX payment_stores_organization_id_id_index ON __studio__.payment_stores USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX payment_stores_provider_account_ref_mode_index ON __studio__.payment_stores USING btree (provider, account_ref, mode);

-- statement

CREATE UNIQUE INDEX payment_stores_webhook_token_index ON __studio__.payment_stores USING btree (webhook_token);

-- statement

CREATE UNIQUE INDEX payroll_rule_identity ON __studio__.payroll_rules USING btree (organization_id, name, starts_on);

-- statement

CREATE UNIQUE INDEX payroll_statement_revisions ON __studio__.payroll_statements USING btree (organization_id, branch_id, performer_id, starts_on, ends_on, revision);

-- statement

CREATE INDEX performer_occupancies_active_start_index ON __studio__.performer_occupancies USING btree (organization_id, performer_id, starts_at) WHERE active;

-- statement

CREATE UNIQUE INDEX performer_occupancies_organization_id_id_index ON __studio__.performer_occupancies USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX performers_organization_id_account_id_index ON __studio__.performers USING btree (organization_id, account_id);

-- statement

CREATE UNIQUE INDEX performers_organization_id_id_index ON __studio__.performers USING btree (organization_id, id);

-- statement

CREATE INDEX promotions_organization_id_active_index ON __studio__.promotions USING btree (organization_id, active);

-- statement

CREATE UNIQUE INDEX publication_versions_form_release_key ON __studio__.publication_versions USING btree (form_id, release_actor_id, release_key) WHERE (release_key IS NOT NULL);

-- statement

CREATE UNIQUE INDEX publication_versions_organization_id_id_index ON __studio__.publication_versions USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX publications_organization_id_index ON __studio__.publications USING btree (organization_id) WHERE legacy;

-- statement

CREATE INDEX schedule_rules_local_day_index ON __studio__.schedule_rules USING btree (organization_id, branch_id, performer_id, day, weekday);

-- statement

CREATE UNIQUE INDEX schedule_rules_source_rule_id_day_index ON __studio__.schedule_rules USING btree (source_rule_id, day);

-- statement

CREATE INDEX service_branches_organization_id_branch_id_service_id_index ON __studio__.service_branches USING btree (organization_id, branch_id, service_id);

-- statement

CREATE UNIQUE INDEX service_categories_organization_id_id_index ON __studio__.service_categories USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX service_categories_organization_id_name_index ON __studio__.service_categories USING btree (organization_id, name) WHERE (owner_branch_id IS NULL);

-- statement

CREATE UNIQUE INDEX service_categories_owner_branch_id_name_index ON __studio__.service_categories USING btree (owner_branch_id, name);

-- statement

CREATE INDEX services_organization_id_category_id_index ON __studio__.services USING btree (organization_id, category_id);

-- statement

CREATE UNIQUE INDEX services_organization_id_id_index ON __studio__.services USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX shift_cancellation_items_cancellation_id_booking_id_index ON __studio__.shift_cancellation_items USING btree (cancellation_id, booking_id);

-- statement

CREATE UNIQUE INDEX shift_cancellation_items_cancellation_id_session_id_index ON __studio__.shift_cancellation_items USING btree (cancellation_id, session_id);

-- statement

CREATE INDEX shift_cancellation_items_session_id_index ON __studio__.shift_cancellation_items USING btree (session_id);

-- statement

CREATE UNIQUE INDEX shift_cancellations_organization_id_id_index ON __studio__.shift_cancellations USING btree (organization_id, id);

-- statement

CREATE UNIQUE INDEX staff_personnel_organization_id_membership_id_index ON __studio__.staff_personnel USING btree (organization_id, membership_id);

-- statement

CREATE UNIQUE INDEX staff_personnel_organization_id_performer_id_index ON __studio__.staff_personnel USING btree (organization_id, performer_id);

-- statement

CREATE INDEX undo_receipts_expires_at_index ON __studio__.undo_receipts USING btree (expires_at);

-- statement

CREATE INDEX undo_receipts_organization_id_subject_id_index ON __studio__.undo_receipts USING btree (organization_id, subject_id);

-- statement

CREATE UNIQUE INDEX undo_receipts_token_digest_index ON __studio__.undo_receipts USING btree (token_digest);

-- statement

CREATE UNIQUE INDEX visit_passes_attempt_id_index ON __studio__.visit_passes USING btree (attempt_id);

-- statement

CREATE UNIQUE INDEX visit_passes_organization_id_id_index ON __studio__.visit_passes USING btree (organization_id, id);

-- statement

CREATE INDEX visit_passes_renewed_from_id_index ON __studio__.visit_passes USING btree (renewed_from_id);

-- statement

CREATE INDEX wait_entries_organization_id_branch_id_service_id_index ON __studio__.wait_entries USING btree (organization_id, branch_id, service_id) WHERE (closed_at IS NULL);

-- statement

CREATE UNIQUE INDEX wait_invitations_token_hash_index ON __studio__.wait_invitations USING btree (token_hash);

-- statement

CREATE TRIGGER advance_booking_revision BEFORE UPDATE ON __studio__.bookings FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_advance_booking_revision();

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.analytics_connections FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('analytics_connection', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.benefit_types FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('benefit_type', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.booking_categories FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('booking_category', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.booking_reservations FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('booking_reservation', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.booking_series_templates FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('booking_series_template', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.bookings FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('booking', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.branch_category_settings FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('branch_category_setting', 'category_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.branch_overview_layouts FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('branch_overview_layout', 'account_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.branch_panel_preferences FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('branch_panel', 'account_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.branches FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('branch', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.calendar_links FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('calendar_link', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.campaigns FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('campaign', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.cash_entries FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('cash_entry', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.certificate_entries FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('certificate_entry', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.class_series FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('class_series', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.class_sessions FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('class_session', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.client_credentials FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('client_credential', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.customer_bonus_entries FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('bonus_entry', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.customer_categories FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('customer_category', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.customer_consents FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('customer_consent', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.customer_discounts FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('discount', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.customer_email_contacts FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('customer_email_contact', 'customer_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.customer_segments FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('customer_segment', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.customers FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('customer', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.dashboard_layouts FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('dashboard_layout', 'account_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.data_exchange_files FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('data_exchange_file', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.direct_costs FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('direct_cost', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.direct_imports FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('direct_import', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.gift_certificates FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('certificate', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.invitation_branches FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('invitation_assignment', 'invitation_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.membership_branches FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('membership_assignment', 'membership_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.notes FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('note', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.notification_rules FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('notification_rule', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.offerings FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('offering', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.online_booking_hours FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('online_hours', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.pass_entries FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('pass_entry', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.pass_visits FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('pass_visit', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payment_attempts FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('payment_attempt', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payment_decisions FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('payment_decision', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payment_policies FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('payment_policy', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payment_receipts FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('receipt', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payment_refunds FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('refund', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payment_shares FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('payment_share', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payment_stores FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('payment_store', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payroll_rules FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('payroll_rule', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.payroll_statements FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('payroll_statement', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.performer_branches FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('performer_assignment', 'performer_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.performers FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('performer', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.promotions FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('promotion', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.publication_versions FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('publication_version', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.publications FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('publication', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.schedule_rules FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('schedule_rule', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.service_branches FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('service_assignment', 'service_id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.service_categories FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('category', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.services FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('service', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.shift_cancellations FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('shift_cancellation', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.staff_personnel FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('staff_personnel', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.visit_passes FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('pass', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.wait_entries FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('wait_entry', 'id');

-- statement

CREATE TRIGGER capture_business_change AFTER INSERT OR DELETE OR UPDATE ON __studio__.wait_invitations FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_change('wait_invitation', 'id');

-- statement

CREATE TRIGGER capture_visit_change BEFORE INSERT ON __studio__.booking_events FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_capture_visit();

-- statement

CREATE TRIGGER describe_event BEFORE INSERT ON __studio__.audit_events FOR EACH ROW EXECUTE FUNCTION __studio__.ritmica_describe_event();

-- statement

CREATE TRIGGER email_delivery_transition AFTER INSERT OR UPDATE OF status ON __studio__.notification_deliveries FOR EACH ROW EXECUTE FUNCTION __studio__.audit_email_delivery_transition();

-- statement

CREATE TRIGGER public_catalog_revision AFTER INSERT OR DELETE OR UPDATE ON __studio__.branch_category_settings FOR EACH ROW EXECUTE FUNCTION __studio__.bump_public_catalog_revision();

-- statement

CREATE TRIGGER public_catalog_revision AFTER INSERT OR DELETE OR UPDATE ON __studio__.branches FOR EACH ROW EXECUTE FUNCTION __studio__.bump_public_catalog_revision();

-- statement

CREATE TRIGGER public_catalog_revision AFTER INSERT OR DELETE OR UPDATE ON __studio__.offerings FOR EACH ROW EXECUTE FUNCTION __studio__.bump_public_catalog_revision();

-- statement

CREATE TRIGGER public_catalog_revision AFTER INSERT OR DELETE OR UPDATE ON __studio__.performers FOR EACH ROW EXECUTE FUNCTION __studio__.bump_public_catalog_revision();

-- statement

CREATE TRIGGER public_catalog_revision AFTER INSERT OR DELETE OR UPDATE ON __studio__.service_branches FOR EACH ROW EXECUTE FUNCTION __studio__.bump_public_catalog_revision();

-- statement

CREATE TRIGGER public_catalog_revision AFTER INSERT OR DELETE OR UPDATE ON __studio__.service_categories FOR EACH ROW EXECUTE FUNCTION __studio__.bump_public_catalog_revision();

-- statement

CREATE TRIGGER public_catalog_revision AFTER INSERT OR DELETE OR UPDATE ON __studio__.services FOR EACH ROW EXECUTE FUNCTION __studio__.bump_public_catalog_revision();

-- statement

CREATE TRIGGER ritmica_refresh_inherited_prices AFTER UPDATE OF price_min_minor ON __studio__.services FOR EACH ROW WHEN ((old.price_min_minor IS DISTINCT FROM new.price_min_minor)) EXECUTE FUNCTION __studio__.ritmica_refresh_inherited_prices();

-- statement

ALTER TABLE ONLY __studio__.analytics_connections
    ADD CONSTRAINT analytics_connections_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.analytics_deliveries
    ADD CONSTRAINT analytics_deliveries_connection_id_fkey FOREIGN KEY (connection_id, organization_id) REFERENCES __studio__.analytics_connections(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.analytics_deliveries
    ADD CONSTRAINT analytics_deliveries_event_id_fkey FOREIGN KEY (event_id, organization_id) REFERENCES __studio__.booking_events(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.analytics_deliveries
    ADD CONSTRAINT analytics_deliveries_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.availability_days
    ADD CONSTRAINT availability_days_performer_id_fkey FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES __studio__.performer_branches(performer_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.benefit_types
    ADD CONSTRAINT benefit_types_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.benefit_types
    ADD CONSTRAINT benefit_types_owner_branch_id_fkey FOREIGN KEY (owner_branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_attributions
    ADD CONSTRAINT booking_attributions_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_attributions
    ADD CONSTRAINT booking_attributions_connection_id_fkey FOREIGN KEY (connection_id, organization_id) REFERENCES __studio__.analytics_connections(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_attributions
    ADD CONSTRAINT booking_attributions_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.booking_attributions
    ADD CONSTRAINT booking_attributions_origin_booking_id_fkey FOREIGN KEY (origin_booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_categories
    ADD CONSTRAINT booking_categories_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.booking_commands
    ADD CONSTRAINT booking_commands_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.booking_events
    ADD CONSTRAINT booking_events_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.booking_events
    ADD CONSTRAINT booking_events_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_events
    ADD CONSTRAINT booking_events_refund_id_fkey FOREIGN KEY (refund_id) REFERENCES __studio__.payment_refunds(id);

-- statement

ALTER TABLE ONLY __studio__.booking_events
    ADD CONSTRAINT booking_events_related_booking_id_fkey FOREIGN KEY (related_booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_funnel_events
    ADD CONSTRAINT booking_funnel_events_form_id_fkey FOREIGN KEY (form_id) REFERENCES __studio__.publications(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.booking_funnel_events
    ADD CONSTRAINT booking_funnel_events_version_id_fkey FOREIGN KEY (version_id) REFERENCES __studio__.publication_versions(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.booking_media
    ADD CONSTRAINT booking_media_form_id_fkey FOREIGN KEY (form_id) REFERENCES __studio__.publications(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.booking_reservations
    ADD CONSTRAINT booking_reservations_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_reservations
    ADD CONSTRAINT booking_reservations_converted_booking_id_fkey FOREIGN KEY (converted_booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_reservations
    ADD CONSTRAINT booking_reservations_occupancy_id_fkey FOREIGN KEY (occupancy_id, organization_id) REFERENCES __studio__.performer_occupancies(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_reservations
    ADD CONSTRAINT booking_reservations_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.booking_reservations
    ADD CONSTRAINT booking_reservations_parent_booking_id_fkey FOREIGN KEY (parent_booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_reservations
    ADD CONSTRAINT booking_reservations_performer_id_fkey FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES __studio__.performer_branches(performer_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.booking_reservations
    ADD CONSTRAINT booking_reservations_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_series_templates
    ADD CONSTRAINT booking_series_templates_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.booking_series_templates
    ADD CONSTRAINT booking_series_templates_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_attendance_actor_id_fkey FOREIGN KEY (attendance_actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_occupancy_id_fkey FOREIGN KEY (occupancy_id, organization_id) REFERENCES __studio__.performer_occupancies(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_performer_id_fkey FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES __studio__.performer_branches(performer_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_rescheduled_from_id_fkey FOREIGN KEY (rescheduled_from_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.bookings
    ADD CONSTRAINT bookings_session_id_fkey FOREIGN KEY (session_id, organization_id, branch_id, service_id) REFERENCES __studio__.class_sessions(id, organization_id, branch_id, service_id);

-- statement

ALTER TABLE ONLY __studio__.branch_category_settings
    ADD CONSTRAINT branch_category_settings_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.branch_category_settings
    ADD CONSTRAINT branch_category_settings_category_id_fkey FOREIGN KEY (category_id, organization_id) REFERENCES __studio__.service_categories(id, organization_id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.branch_category_settings
    ADD CONSTRAINT branch_category_settings_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.branch_overview_layouts
    ADD CONSTRAINT branch_overview_layouts_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.branch_overview_layouts
    ADD CONSTRAINT branch_overview_layouts_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.branch_overview_layouts
    ADD CONSTRAINT branch_overview_layouts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.branch_panel_preferences
    ADD CONSTRAINT branch_panel_preferences_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.branch_panel_preferences
    ADD CONSTRAINT branch_panel_preferences_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES __studio__.branches(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.branches
    ADD CONSTRAINT branches_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.calendar_links
    ADD CONSTRAINT calendar_links_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.calendar_links
    ADD CONSTRAINT calendar_links_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.campaign_recipients
    ADD CONSTRAINT campaign_recipients_campaign_id_fkey FOREIGN KEY (campaign_id, organization_id) REFERENCES __studio__.campaigns(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.campaign_recipients
    ADD CONSTRAINT campaign_recipients_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.campaign_recipients
    ADD CONSTRAINT campaign_recipients_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.campaigns
    ADD CONSTRAINT campaigns_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.campaigns
    ADD CONSTRAINT campaigns_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.campaigns
    ADD CONSTRAINT campaigns_segment_id_fkey FOREIGN KEY (segment_id, organization_id) REFERENCES __studio__.customer_segments(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.cash_entries
    ADD CONSTRAINT cash_entries_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.cash_entries
    ADD CONSTRAINT cash_entries_attempt_id_fkey FOREIGN KEY (attempt_id, organization_id) REFERENCES __studio__.payment_attempts(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.cash_entries
    ADD CONSTRAINT cash_entries_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.cash_entries
    ADD CONSTRAINT cash_entries_refund_id_fkey FOREIGN KEY (refund_id, organization_id) REFERENCES __studio__.payment_refunds(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.certificate_entries
    ADD CONSTRAINT certificate_entries_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.certificate_entries
    ADD CONSTRAINT certificate_entries_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.certificate_entries
    ADD CONSTRAINT certificate_entries_certificate_id_fkey FOREIGN KEY (certificate_id, organization_id) REFERENCES __studio__.gift_certificates(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.certificate_entries
    ADD CONSTRAINT certificate_entries_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.class_series
    ADD CONSTRAINT class_series_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.class_series
    ADD CONSTRAINT class_series_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.class_sessions
    ADD CONSTRAINT class_sessions_occupancy_id_fkey FOREIGN KEY (occupancy_id, organization_id) REFERENCES __studio__.performer_occupancies(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.class_sessions
    ADD CONSTRAINT class_sessions_performer_id_fkey FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES __studio__.performer_branches(performer_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.class_sessions
    ADD CONSTRAINT class_sessions_series_id_fkey FOREIGN KEY (series_id, organization_id, branch_id, service_id) REFERENCES __studio__.class_series(id, organization_id, branch_id, service_id);

-- statement

ALTER TABLE ONLY __studio__.client_attempts
    ADD CONSTRAINT client_attempts_flow_id_fkey FOREIGN KEY (flow_id) REFERENCES __studio__.client_flows(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.client_credentials
    ADD CONSTRAINT client_credentials_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.client_credentials
    ADD CONSTRAINT client_credentials_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.client_email_changes
    ADD CONSTRAINT client_email_changes_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.client_email_changes
    ADD CONSTRAINT client_email_changes_flow_id_fkey FOREIGN KEY (flow_id) REFERENCES __studio__.client_flows(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.client_flows
    ADD CONSTRAINT client_flows_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.client_flows
    ADD CONSTRAINT client_flows_form_id_fkey FOREIGN KEY (form_id, organization_id) REFERENCES __studio__.publications(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.client_flows
    ADD CONSTRAINT client_flows_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.customer_bonus_entries
    ADD CONSTRAINT customer_bonus_entries_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.customer_bonus_entries
    ADD CONSTRAINT customer_bonus_entries_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.customer_bonus_entries
    ADD CONSTRAINT customer_bonus_entries_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.customer_bonus_entries
    ADD CONSTRAINT customer_bonus_entries_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.customer_categories
    ADD CONSTRAINT customer_categories_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.customer_consents
    ADD CONSTRAINT customer_consents_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.customer_consents
    ADD CONSTRAINT customer_consents_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.customer_consents
    ADD CONSTRAINT customer_consents_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.customer_discounts
    ADD CONSTRAINT customer_discounts_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.customer_discounts
    ADD CONSTRAINT customer_discounts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.customer_discounts
    ADD CONSTRAINT customer_discounts_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.customer_email_contacts
    ADD CONSTRAINT customer_email_contacts_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES __studio__.customers(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.customer_email_contacts
    ADD CONSTRAINT customer_email_contacts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.customer_segments
    ADD CONSTRAINT customer_segments_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.customers
    ADD CONSTRAINT customers_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.customers
    ADD CONSTRAINT customers_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.customers
    ADD CONSTRAINT customers_category_id_fkey FOREIGN KEY (category_id, organization_id) REFERENCES __studio__.customer_categories(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.customers
    ADD CONSTRAINT customers_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.customers
    ADD CONSTRAINT customers_performer_id_fkey FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES __studio__.performer_branches(performer_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.dashboard_layouts
    ADD CONSTRAINT dashboard_layouts_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.dashboard_layouts
    ADD CONSTRAINT dashboard_layouts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.data_exchange_files
    ADD CONSTRAINT data_exchange_files_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.data_exchange_files
    ADD CONSTRAINT data_exchange_files_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.data_exchange_files
    ADD CONSTRAINT data_exchange_files_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.direct_costs
    ADD CONSTRAINT direct_costs_connection_id_fkey FOREIGN KEY (connection_id, organization_id) REFERENCES __studio__.analytics_connections(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.direct_costs
    ADD CONSTRAINT direct_costs_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.direct_imports
    ADD CONSTRAINT direct_imports_connection_id_fkey FOREIGN KEY (connection_id, organization_id) REFERENCES __studio__.analytics_connections(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.direct_imports
    ADD CONSTRAINT direct_imports_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.email_audit_events
    ADD CONSTRAINT email_audit_events_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.email_audit_events
    ADD CONSTRAINT email_audit_events_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.email_challenges
    ADD CONSTRAINT email_challenges_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.email_challenges
    ADD CONSTRAINT email_challenges_flow_id_fkey FOREIGN KEY (flow_id) REFERENCES __studio__.client_flows(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.email_challenges
    ADD CONSTRAINT email_challenges_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.email_contact_drafts
    ADD CONSTRAINT email_contact_drafts_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.email_contact_drafts
    ADD CONSTRAINT email_contact_drafts_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES __studio__.customers(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.email_contact_drafts
    ADD CONSTRAINT email_contact_drafts_flow_id_fkey FOREIGN KEY (flow_id) REFERENCES __studio__.client_flows(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.email_contact_drafts
    ADD CONSTRAINT email_contact_drafts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.email_delivery_transitions
    ADD CONSTRAINT email_delivery_transitions_delivery_id_fkey FOREIGN KEY (delivery_id) REFERENCES __studio__.notification_deliveries(id) ON DELETE SET NULL;

-- statement

ALTER TABLE ONLY __studio__.gift_certificates
    ADD CONSTRAINT gift_certificates_account_branch_id_fkey FOREIGN KEY (account_branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.gift_certificates
    ADD CONSTRAINT gift_certificates_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.gift_certificates
    ADD CONSTRAINT gift_certificates_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.gift_certificates
    ADD CONSTRAINT gift_certificates_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.invitation_branches
    ADD CONSTRAINT invitation_branches_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.invitation_branches
    ADD CONSTRAINT invitation_branches_invitation_id_fkey FOREIGN KEY (invitation_id, organization_id) REFERENCES public.invitations(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.invitation_branches
    ADD CONSTRAINT invitation_branches_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.membership_branches
    ADD CONSTRAINT membership_branches_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.membership_branches
    ADD CONSTRAINT membership_branches_membership_id_fkey FOREIGN KEY (membership_id, organization_id) REFERENCES public.memberships(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.membership_branches
    ADD CONSTRAINT membership_branches_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_author_id_fkey FOREIGN KEY (author_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_performer_id_fkey FOREIGN KEY (performer_id, organization_id) REFERENCES __studio__.performers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_series_id_fkey FOREIGN KEY (series_id, organization_id) REFERENCES __studio__.class_series(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.notes
    ADD CONSTRAINT notes_session_id_fkey FOREIGN KEY (session_id, organization_id) REFERENCES __studio__.class_sessions(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.notification_deliveries
    ADD CONSTRAINT notification_deliveries_event_id_fkey FOREIGN KEY (event_id) REFERENCES __studio__.booking_events(id);

-- statement

ALTER TABLE ONLY __studio__.notification_deliveries
    ADD CONSTRAINT notification_deliveries_rule_id_fkey FOREIGN KEY (rule_id) REFERENCES __studio__.notification_rules(id);

-- statement

ALTER TABLE ONLY __studio__.notification_rules
    ADD CONSTRAINT notification_rules_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.offerings
    ADD CONSTRAINT offerings_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.offerings
    ADD CONSTRAINT offerings_performer_id_fkey FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES __studio__.performer_branches(performer_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.offerings
    ADD CONSTRAINT offerings_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.online_booking_hours
    ADD CONSTRAINT online_booking_hours_branch_id_fkey FOREIGN KEY (branch_id) REFERENCES __studio__.branches(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.online_booking_hours
    ADD CONSTRAINT online_booking_hours_performer_id_fkey FOREIGN KEY (performer_id) REFERENCES __studio__.performers(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.pass_entries
    ADD CONSTRAINT pass_entries_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.pass_entries
    ADD CONSTRAINT pass_entries_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.pass_entries
    ADD CONSTRAINT pass_entries_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.pass_entries
    ADD CONSTRAINT pass_entries_pass_id_fkey FOREIGN KEY (pass_id, organization_id) REFERENCES __studio__.visit_passes(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.pass_visits
    ADD CONSTRAINT pass_visits_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.pass_visits
    ADD CONSTRAINT pass_visits_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.pass_visits
    ADD CONSTRAINT pass_visits_pass_id_fkey FOREIGN KEY (pass_id, organization_id) REFERENCES __studio__.visit_passes(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_attempts
    ADD CONSTRAINT payment_attempts_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.payment_attempts
    ADD CONSTRAINT payment_attempts_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_attempts
    ADD CONSTRAINT payment_attempts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payment_attempts
    ADD CONSTRAINT payment_attempts_store_id_fkey FOREIGN KEY (store_id, organization_id) REFERENCES __studio__.payment_stores(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_decisions
    ADD CONSTRAINT payment_decisions_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.payment_decisions
    ADD CONSTRAINT payment_decisions_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_decisions
    ADD CONSTRAINT payment_decisions_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payment_decisions
    ADD CONSTRAINT payment_decisions_share_id_fkey FOREIGN KEY (share_id, organization_id) REFERENCES __studio__.payment_shares(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_policies
    ADD CONSTRAINT payment_policies_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payment_policies
    ADD CONSTRAINT payment_policies_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_policies
    ADD CONSTRAINT payment_policies_store_id_fkey FOREIGN KEY (store_id, organization_id) REFERENCES __studio__.payment_stores(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_receipts
    ADD CONSTRAINT payment_receipts_attempt_id_fkey FOREIGN KEY (attempt_id, organization_id) REFERENCES __studio__.payment_attempts(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_receipts
    ADD CONSTRAINT payment_receipts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payment_receipts
    ADD CONSTRAINT payment_receipts_refund_id_fkey FOREIGN KEY (refund_id, organization_id) REFERENCES __studio__.payment_refunds(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_receipts
    ADD CONSTRAINT payment_receipts_share_id_fkey FOREIGN KEY (share_id, organization_id) REFERENCES __studio__.payment_shares(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_refunds
    ADD CONSTRAINT payment_refunds_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.payment_refunds
    ADD CONSTRAINT payment_refunds_attempt_id_fkey FOREIGN KEY (attempt_id, organization_id) REFERENCES __studio__.payment_attempts(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_refunds
    ADD CONSTRAINT payment_refunds_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payment_refunds
    ADD CONSTRAINT payment_refunds_share_id_fkey FOREIGN KEY (share_id, organization_id) REFERENCES __studio__.payment_shares(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_shares
    ADD CONSTRAINT payment_shares_attempt_id_fkey FOREIGN KEY (attempt_id, organization_id) REFERENCES __studio__.payment_attempts(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_shares
    ADD CONSTRAINT payment_shares_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payment_shares
    ADD CONSTRAINT payment_shares_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payment_stores
    ADD CONSTRAINT payment_stores_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payroll_rules
    ADD CONSTRAINT payroll_rules_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payroll_statements
    ADD CONSTRAINT payroll_statements_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.payroll_statements
    ADD CONSTRAINT payroll_statements_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.payroll_statements
    ADD CONSTRAINT payroll_statements_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.payroll_statements
    ADD CONSTRAINT payroll_statements_performer_id_fkey FOREIGN KEY (performer_id, organization_id) REFERENCES __studio__.performers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.performer_branches
    ADD CONSTRAINT performer_branches_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.performer_branches
    ADD CONSTRAINT performer_branches_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.performer_branches
    ADD CONSTRAINT performer_branches_performer_id_fkey FOREIGN KEY (performer_id, organization_id) REFERENCES __studio__.performers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.performer_occupancies
    ADD CONSTRAINT performer_occupancies_performer_id_fkey FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES __studio__.performer_branches(performer_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.performers
    ADD CONSTRAINT performers_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.performers
    ADD CONSTRAINT performers_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.promotions
    ADD CONSTRAINT promotions_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.promotions
    ADD CONSTRAINT promotions_owner_branch_id_fkey FOREIGN KEY (owner_branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.public_catalog_revisions
    ADD CONSTRAINT public_catalog_revisions_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.publication_versions
    ADD CONSTRAINT publication_versions_form_id_fkey FOREIGN KEY (form_id, organization_id) REFERENCES __studio__.publications(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.publication_versions
    ADD CONSTRAINT publication_versions_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.publication_versions
    ADD CONSTRAINT publication_versions_release_actor_id_fkey FOREIGN KEY (release_actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.publications
    ADD CONSTRAINT publications_active_version_fkey FOREIGN KEY (organization_id, id, version_id) REFERENCES __studio__.publication_versions(organization_id, form_id, id);

-- statement

ALTER TABLE ONLY __studio__.publications
    ADD CONSTRAINT publications_draft_by_fkey FOREIGN KEY (draft_by) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.publications
    ADD CONSTRAINT publications_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.publications
    ADD CONSTRAINT publications_ready_by_fkey FOREIGN KEY (ready_by) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.publications
    ADD CONSTRAINT publications_version_id_fkey FOREIGN KEY (version_id, organization_id) REFERENCES __studio__.publication_versions(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.schedule_rules
    ADD CONSTRAINT schedule_rules_performer_id_fkey FOREIGN KEY (performer_id, organization_id, branch_id) REFERENCES __studio__.performer_branches(performer_id, organization_id, branch_id);

-- statement

ALTER TABLE ONLY __studio__.schedule_rules
    ADD CONSTRAINT schedule_rules_source_rule_id_fkey FOREIGN KEY (source_rule_id) REFERENCES __studio__.schedule_rules(id) ON DELETE CASCADE;

-- statement

ALTER TABLE ONLY __studio__.service_branches
    ADD CONSTRAINT service_branches_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.service_branches
    ADD CONSTRAINT service_branches_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.service_branches
    ADD CONSTRAINT service_branches_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.service_categories
    ADD CONSTRAINT service_categories_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.service_categories
    ADD CONSTRAINT service_categories_owner_branch_id_fkey FOREIGN KEY (owner_branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.services
    ADD CONSTRAINT services_category_id_fkey FOREIGN KEY (category_id, organization_id) REFERENCES __studio__.service_categories(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.services
    ADD CONSTRAINT services_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.services
    ADD CONSTRAINT services_owner_branch_id_fkey FOREIGN KEY (owner_branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellation_items
    ADD CONSTRAINT shift_cancellation_items_booking_id_fkey FOREIGN KEY (booking_id, organization_id) REFERENCES __studio__.bookings(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellation_items
    ADD CONSTRAINT shift_cancellation_items_cancellation_id_fkey FOREIGN KEY (cancellation_id, organization_id) REFERENCES __studio__.shift_cancellations(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellation_items
    ADD CONSTRAINT shift_cancellation_items_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellation_items
    ADD CONSTRAINT shift_cancellation_items_session_id_fkey FOREIGN KEY (session_id, organization_id) REFERENCES __studio__.class_sessions(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellations
    ADD CONSTRAINT shift_cancellations_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellations
    ADD CONSTRAINT shift_cancellations_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellations
    ADD CONSTRAINT shift_cancellations_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellations
    ADD CONSTRAINT shift_cancellations_performer_id_fkey FOREIGN KEY (performer_id, organization_id) REFERENCES __studio__.performers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.shift_cancellations
    ADD CONSTRAINT shift_cancellations_session_id_fkey FOREIGN KEY (session_id, organization_id) REFERENCES __studio__.class_sessions(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.staff_personnel
    ADD CONSTRAINT staff_personnel_membership_id_fkey FOREIGN KEY (membership_id, organization_id) REFERENCES public.memberships(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.staff_personnel
    ADD CONSTRAINT staff_personnel_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.staff_personnel
    ADD CONSTRAINT staff_personnel_performer_id_fkey FOREIGN KEY (performer_id, organization_id) REFERENCES __studio__.performers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.undo_receipts
    ADD CONSTRAINT undo_receipts_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.undo_receipts
    ADD CONSTRAINT undo_receipts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.visit_passes
    ADD CONSTRAINT visit_passes_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.accounts(id);

-- statement

ALTER TABLE ONLY __studio__.visit_passes
    ADD CONSTRAINT visit_passes_attempt_id_fkey FOREIGN KEY (attempt_id, organization_id) REFERENCES __studio__.payment_attempts(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.visit_passes
    ADD CONSTRAINT visit_passes_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.visit_passes
    ADD CONSTRAINT visit_passes_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.visit_passes
    ADD CONSTRAINT visit_passes_renewed_from_id_fkey FOREIGN KEY (renewed_from_id, organization_id) REFERENCES __studio__.visit_passes(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.visit_passes
    ADD CONSTRAINT visit_passes_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.wait_entries
    ADD CONSTRAINT wait_entries_branch_id_fkey FOREIGN KEY (branch_id, organization_id) REFERENCES __studio__.branches(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.wait_entries
    ADD CONSTRAINT wait_entries_customer_id_fkey FOREIGN KEY (customer_id, organization_id) REFERENCES __studio__.customers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.wait_entries
    ADD CONSTRAINT wait_entries_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

-- statement

ALTER TABLE ONLY __studio__.wait_entries
    ADD CONSTRAINT wait_entries_performer_id_fkey FOREIGN KEY (performer_id, organization_id) REFERENCES __studio__.performers(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.wait_entries
    ADD CONSTRAINT wait_entries_service_id_fkey FOREIGN KEY (service_id, organization_id) REFERENCES __studio__.services(id, organization_id);

-- statement

ALTER TABLE ONLY __studio__.wait_invitations
    ADD CONSTRAINT wait_invitations_entry_id_fkey FOREIGN KEY (entry_id) REFERENCES __studio__.wait_entries(id);

-- statement

ALTER TABLE ONLY __studio__.wait_invitations
    ADD CONSTRAINT wait_invitations_performer_id_fkey FOREIGN KEY (performer_id) REFERENCES __studio__.performers(id);
