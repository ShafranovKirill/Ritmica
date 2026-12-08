defmodule Ritmica.Repo.Migrations.CaptureBusinessEvents do
  use Ecto.Migration

  # Only domain records belong here. Bookings have their own durable event stream.
  # Each entry specifies its public entity type and, for composite keys, its main ID.
  @entities [
    accounts: :account,
    workplace_credentials: {:workplace_credential, :account_id},
    client_credentials: :client_credential,
    client_email_credentials: :client_email_credential,
    organizations: :organization,
    branches: :branch,
    performers: :performer,
    services: :service,
    service_categories: :category,
    offerings: :offering,
    branch_category_settings: {:branch_category_setting, :category_id},
    service_branches: {:service_assignment, :service_id},
    performer_branches: {:performer_assignment, :performer_id},
    memberships: :membership,
    invitations: :invitation,
    membership_branches: {:membership_assignment, :membership_id},
    invitation_branches: {:invitation_assignment, :invitation_id},
    staff_personnel: :staff_personnel,
    onboarding_cards: {:onboarding_card, :organization_id},
    onboarding_drafts: :onboarding_draft,
    customers: :customer,
    customer_categories: :customer_category,
    customer_segments: :customer_segment,
    customer_discounts: :discount,
    customer_consents: :customer_consent,
    customer_email_contacts: {:customer_email_contact, :customer_id},
    customer_bonus_entries: :bonus_entry,
    notes: :note,
    promotions: :promotion,
    calendar_links: :calendar_link,
    schedule_rules: :schedule_rule,
    online_booking_hours: :online_hours,
    class_series: :class_series,
    class_sessions: :class_session,
    booking_series_templates: :booking_series_template,
    booking_reservations: :booking_reservation,
    booking_categories: :booking_category,
    wait_entries: :wait_entry,
    wait_invitations: :wait_invitation,
    shift_cancellations: :shift_cancellation,
    benefit_types: :benefit_type,
    visit_passes: :pass,
    gift_certificates: :certificate,
    pass_visits: :pass_visit,
    payment_shares: :payment_share,
    direct_costs: :direct_cost,
    bookings: :booking,
    pass_entries: :pass_entry,
    certificate_entries: :certificate_entry,
    payment_attempts: :payment_attempt,
    payment_decisions: :payment_decision,
    payment_refunds: :refund,
    payment_receipts: :receipt,
    payment_stores: :payment_store,
    payment_policies: :payment_policy,
    cash_entries: :cash_entry,
    payroll_rules: :payroll_rule,
    payroll_statements: :payroll_statement,
    data_exchange_files: :data_exchange_file,
    campaigns: :campaign,
    analytics_connections: :analytics_connection,
    direct_imports: :direct_import,
    notification_rules: :notification_rule,
    site_addresses: :site_address,
    publications: :publication,
    publication_versions: :publication_version,
    dashboard_layouts: {:dashboard_layout, :account_id},
    branch_overview_layouts: {:branch_overview_layout, :account_id},
    branch_panel_preferences: {:branch_panel, :account_id}
  ]

  def up do
    execute "ALTER TABLE audit_events ALTER COLUMN actor_id DROP NOT NULL"
    # Historical identifiers must survive removal of their live entity or account.
    for field <- [:actor_id, :branch_id, :organization_id] do
      execute "ALTER TABLE audit_events DROP CONSTRAINT audit_events_#{field}_fkey"
    end

    alter table(:booking_events) do
      add :audit_changes, :map, null: false, default: %{}
      add :audit_initiator, :string
      add :audit_actor_id, :bigint
    end

    alter table(:audit_events) do
      add :operation, :string
      add :subject_key, :string
      add :subject_type, :string
      add :initiator, :string
      add :changes, :map, null: false, default: %{}
      add :capture_transaction, :bigint
    end

    create index(:audit_events, [:organization_id, :subject_type, :subject_id, :inserted_at])

    create index(:audit_events, [:capture_transaction, :subject_type, :subject_id],
             where: "capture_transaction IS NOT NULL"
           )

    execute """
    CREATE FUNCTION ritmica_subject_type(action text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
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
    $$
    """

    execute """
    UPDATE audit_events SET subject_type = CASE WHEN subject_id IS NOT NULL THEN ritmica_subject_type(action) END,
                            initiator = CASE WHEN actor_id IS NOT NULL THEN 'account' ELSE 'unknown' END
    """

    # Enrich a domain command with the row change made in the same transaction.
    # An uncommitted automatic event can only be claimed once.
    execute """
    CREATE FUNCTION ritmica_describe_event() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE captured audit_events;
    BEGIN
      IF NEW.capture_transaction IS NOT NULL THEN RETURN NEW; END IF;
      IF NEW.action LIKE 'integration.%' THEN
        NEW.subject_key := split_part(NEW.action,'.',2); NEW.subject_type := 'platform_integration';
      ELSIF NEW.subject_id IS NULL AND NEW.action IN ('workplace.login','identity.login','workplace.staff_login','identity.client_login','workplace.address_provisioned') THEN
        NEW.subject_id := NEW.actor_id; NEW.subject_type := 'account';
      END IF;
      NEW.subject_type := coalesce(NEW.subject_type, CASE WHEN NEW.subject_id IS NOT NULL THEN ritmica_subject_type(NEW.action) END);
      NEW.initiator := coalesce(NEW.initiator, nullif(current_setting('ritmica.initiator',true),''),
                                CASE WHEN NEW.actor_id IS NOT NULL THEN 'account' ELSE 'unknown' END);
      SELECT * INTO captured FROM audit_events
        WHERE capture_transaction = txid_current() AND organization_id IS NOT DISTINCT FROM NEW.organization_id
          AND NEW.action NOT IN ('xlsx.export_downloaded','identity.login','workplace.login','workplace.staff_login','identity.client_login')
          AND subject_type = NEW.subject_type AND subject_id = NEW.subject_id
          AND (NEW.branch_id IS NULL OR branch_id = NEW.branch_id)
        ORDER BY id DESC LIMIT 1;
      IF FOUND THEN
        NEW.operation := captured.operation;
        NEW.changes := captured.changes || NEW.changes;
        NEW.branch_id := coalesce(NEW.branch_id,captured.branch_id);
        DELETE FROM audit_events WHERE id = captured.id;
      END IF;
      RETURN NEW;
    END
    $$
    """

    execute "CREATE TRIGGER describe_event BEFORE INSERT ON audit_events FOR EACH ROW EXECUTE FUNCTION ritmica_describe_event()"

    execute """
    CREATE FUNCTION ritmica_capture_change() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE
      before_row jsonb := '{}'; after_row jsonb := '{}'; entity jsonb;
      delta jsonb; masked jsonb := '{}'; org bigint; branch bigint; actor bigint; origin text;
    BEGIN
      IF TG_OP='INSERT' AND TG_TABLE_NAME IN ('branch_panel_preferences','dashboard_layouts','branch_overview_layouts') THEN
        RETURN NULL; -- lazily seeded defaults, preceding the real user change
      END IF;
      #{mask_payloads()}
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
      IF org IS NULL AND branch IS NOT NULL THEN SELECT organization_id INTO org FROM branches WHERE id=branch; END IF;
      IF TG_TABLE_NAME = 'wait_invitations' THEN
        SELECT organization_id,branch_id INTO org,branch FROM wait_entries WHERE id=(entity->>'entry_id')::bigint;
        IF TG_OP = 'UPDATE' AND (delta - ARRAY['delivery_status','provider_id','recipient_digest','recipient_hint']) = '{}'::jsonb THEN RETURN NULL; END IF;
      END IF;
      actor := nullif(current_setting('ritmica.actor', true),'')::bigint;
      origin := coalesce(nullif(current_setting('ritmica.initiator',true),''),'system');
      INSERT INTO audit_events (actor_id,organization_id,branch_id,subject_type,subject_id,action,initiator,changes,inserted_at,capture_transaction,operation)
        VALUES (actor,org,branch,TG_ARGV[0],(entity->>TG_ARGV[1])::bigint,
                TG_ARGV[0] || CASE TG_OP WHEN 'INSERT' THEN '.created' WHEN 'UPDATE' THEN '.updated' ELSE '.deleted' END,
                origin,coalesce(delta,'{}'),clock_timestamp() AT TIME ZONE 'UTC',txid_current(),lower(TG_OP));
      RETURN NULL;
    END
    $$
    """

    execute """
    CREATE FUNCTION ritmica_capture_visit() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE captured audit_events;
    BEGIN
      SELECT * INTO captured FROM audit_events WHERE capture_transaction=txid_current()
        AND subject_type='booking' AND subject_id=NEW.booking_id AND organization_id=NEW.organization_id
        ORDER BY id DESC LIMIT 1;
      IF FOUND THEN
        NEW.audit_changes := captured.changes;
        DELETE FROM audit_events WHERE id=captured.id;
      END IF;
      NEW.audit_initiator := coalesce(nullif(current_setting('ritmica.initiator',true),''),'system');
      NEW.audit_actor_id := nullif(current_setting('ritmica.actor',true),'')::bigint;
      RETURN NEW;
    END
    $$
    """

    execute "CREATE TRIGGER capture_visit_change BEFORE INSERT ON booking_events FOR EACH ROW EXECUTE FUNCTION ritmica_capture_visit()"

    for {table, spec} <- @entities do
      {type, key} = if is_tuple(spec), do: spec, else: {spec, :id}

      execute "CREATE TRIGGER capture_business_change AFTER INSERT OR UPDATE OR DELETE ON #{table} FOR EACH ROW EXECUTE FUNCTION ritmica_capture_change('#{type}','#{key}')"
    end
  end

  # Compare opaque values natively. Avoid turning files, images, drafts and secrets
  # into JSON (and avoid detoasting them on INSERT/DELETE) just to list field names.
  defp mask_payloads do
    fields = [
      branches: ~w(logo_data),
      performers: ~w(photo_data thumbnail_data),
      services: ~w(photo_data public_description_html),
      publications: ~w(draft),
      publication_versions: ~w(content),
      data_exchange_files: ~w(content result),
      staff_personnel: ~w(passport tax_id insurance_number),
      notes: ~w(body),
      workplace_credentials: ~w(password_hash),
      payment_stores: ~w(encrypted_key secret_ref),
      payment_receipts: ~w(payload)
    ]

    Enum.map_join(fields, "\n", fn {table, columns} ->
      checks =
        Enum.map_join(columns, "\n", fn col ->
          """
          IF (TG_OP='INSERT' AND NEW.#{col} IS NOT NULL) OR
             (TG_OP='DELETE' AND OLD.#{col} IS NOT NULL) OR
             (TG_OP='UPDATE' AND OLD.#{col} IS DISTINCT FROM NEW.#{col}) THEN
            masked := masked || jsonb_build_object('#{col}', '{}'::jsonb);
          END IF;
          IF TG_OP <> 'INSERT' THEN OLD.#{col} := NULL; END IF;
          IF TG_OP <> 'DELETE' THEN NEW.#{col} := NULL; END IF;
          """
        end)

      "IF TG_TABLE_NAME='#{table}' THEN\n#{checks}\nEND IF;"
    end)
  end

  def down do
    for {table, _} <- @entities do
      execute "DROP TRIGGER capture_business_change ON #{table}"
    end

    execute "DROP TRIGGER capture_visit_change ON booking_events"
    execute "DROP FUNCTION ritmica_capture_visit()"
    execute "DROP FUNCTION ritmica_capture_change()"
    execute "DROP TRIGGER describe_event ON audit_events"
    execute "DROP FUNCTION ritmica_describe_event()"
    execute "DROP FUNCTION ritmica_subject_type(text)"

    alter table(:audit_events) do
      remove :operation
      remove :subject_key
      remove :capture_transaction
      remove :changes
      remove :initiator
      remove :subject_type
    end

    alter table(:booking_events) do
      remove :audit_changes
      remove :audit_initiator
      remove :audit_actor_id
    end

    for {key, target} <- [
          actor_id: "accounts(id)",
          branch_id: "branches(id, organization_id)",
          organization_id: "organizations(id)"
        ] do
      columns = if key == :branch_id, do: "branch_id, organization_id", else: to_string(key)

      execute "ALTER TABLE audit_events ADD CONSTRAINT audit_events_#{key}_fkey FOREIGN KEY (#{columns}) REFERENCES #{target} NOT VALID"
    end

    # Guest and system history remains readable after an application rollback.
  end
end
