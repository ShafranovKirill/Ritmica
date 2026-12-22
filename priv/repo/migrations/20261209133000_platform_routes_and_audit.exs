defmodule Ritmica.Repo.Migrations.PlatformRoutesAndAudit do
  use Ecto.Migration

  def up do
    limit_active_payment_stores()
    flush()
    register_payment_store_ownership()
    flush()
    register_payment_routes()
    scope_payment_inbox_deduplication()
    create_organization_branch_paths()
    flush()
    scope_primary_publication()
    flush()
    allow_unpublished_branch_paths()
    flush()
    allow_unpublished_branch_path_cleanup()
    flush()
    route_client_attempts()
    flush()
    scope_invited_performers()
    share_email_challenge_budgets()
    flush()
    coordinate_organization_storage()
    route_shared_organization_audit()
    record_studio_migration_failures()
  end

  defp limit_active_payment_stores do
    prefixes = ["public" | existing_studio_schemas()]
    Enum.each(prefixes, &verify_active_choice!/1)
    Enum.each(prefixes, &install_index/1)

    execute("""
    CREATE FUNCTION platform.enforce_one_active_payment_store() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS payment_stores_one_active
        ON %I.payment_stores (organization_id) WHERE active', 'org_' || NEW.organization_id);
      RETURN NEW;
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.enforce_one_active_payment_store() FROM PUBLIC")

    execute("""
    CREATE TRIGGER enforce_one_active_payment_store
    AFTER UPDATE OF source ON platform.organization_routes
    FOR EACH ROW WHEN (OLD.source IS DISTINCT FROM NEW.source AND NEW.source = 'studio')
    EXECUTE FUNCTION platform.enforce_one_active_payment_store()
    """)
  end

  defp install_index(prefix) do
    execute("""
    CREATE UNIQUE INDEX IF NOT EXISTS payment_stores_one_active
    ON #{prefix}.payment_stores (organization_id) WHERE active
    """)
  end

  defp verify_active_choice!(prefix) do
    %{rows: rows} =
      repo().query!("""
      SELECT organization_id
      FROM #{prefix}.payment_stores
      WHERE active
      GROUP BY organization_id
      HAVING count(*) > 1
      ORDER BY organization_id
      """)

    if rows != [] do
      ids = rows |> List.flatten() |> Enum.join(", ")

      raise "Multiple active payment stores in #{prefix} for organizations #{ids}. " <>
              "Select the active store before applying this migration."
    end
  end

  defp existing_studio_schemas do
    %{rows: rows} =
      repo().query!("""
      SELECT n.nspname
      FROM platform.organization_routes r
      JOIN pg_namespace n ON n.nspname = 'org_' || r.organization_id
      JOIN pg_class c ON c.relnamespace = n.oid AND c.relname = 'payment_stores'
      ORDER BY r.organization_id
      """)

    List.flatten(rows)
  end

  defp register_payment_store_ownership do
    execute("LOCK TABLE public.payment_stores IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.payment_store_routes (
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE,
      store_id bigint NOT NULL,
      provider varchar(255) NOT NULL,
      account_ref varchar(255) NOT NULL,
      mode varchar(255) NOT NULL,
      webhook_token uuid NOT NULL UNIQUE,
      PRIMARY KEY (organization_id, store_id),
      UNIQUE (provider, account_ref, mode)
    )
    """)

    execute("""
    INSERT INTO platform.payment_store_routes
      (organization_id, store_id, provider, account_ref, mode, webhook_token)
    SELECT organization_id, id, provider, account_ref, mode, webhook_token
      FROM public.payment_stores
    """)

    flush()

    %{rows: rows} =
      repo().query!("""
      SELECT n.nspname, r.organization_id
      FROM platform.organization_routes r
      JOIN pg_namespace n ON n.nspname = 'org_' || r.organization_id
      WHERE r.source = 'studio'
      ORDER BY r.organization_id
      """)

    for [prefix, org] <- rows do
      execute("""
      INSERT INTO platform.payment_store_routes
        (organization_id, store_id, provider, account_ref, mode, webhook_token)
      SELECT s.organization_id, s.id, s.provider, s.account_ref, s.mode, s.webhook_token
        FROM #{prefix}.payment_stores s
       WHERE s.organization_id = #{org} AND NOT EXISTS (
         SELECT FROM platform.payment_store_routes r
          WHERE (r.organization_id, r.store_id, r.provider, r.account_ref, r.mode, r.webhook_token)
              = (s.organization_id, s.id, s.provider, s.account_ref, s.mode, s.webhook_token)
       )
      """)
    end

    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT SELECT, INSERT ON platform.payment_store_routes TO #{role}")
  end

  defp register_payment_routes do
    execute("""
    CREATE TABLE platform.payment_routes (
      reference uuid PRIMARY KEY,
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE,
      attempt_id bigint NOT NULL,
      store_id bigint
    )
    """)

    execute("""
    INSERT INTO platform.payment_routes (reference, organization_id, attempt_id, store_id)
    SELECT reference, organization_id, id, store_id
      FROM public.payment_attempts
    ON CONFLICT (reference) DO NOTHING
    """)

    for {prefix, organization_id} <- payment_attempt_schemas() do
      execute("""
      INSERT INTO platform.payment_routes (reference, organization_id, attempt_id, store_id)
      SELECT reference, organization_id, id, store_id
        FROM #{prefix}.payment_attempts
       WHERE organization_id = #{organization_id}
      ON CONFLICT (reference) DO NOTHING
      """)
    end

    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT SELECT, INSERT ON platform.payment_routes TO #{role}")
  end

  defp payment_attempt_schemas do
    %{rows: rows} =
      repo().query!("""
      SELECT n.nspname, r.organization_id
      FROM platform.organization_routes r
      JOIN pg_namespace n ON n.nspname = 'org_' || r.organization_id
      JOIN pg_class c ON c.relnamespace = n.oid AND c.relname = 'payment_attempts'
      WHERE r.source = 'studio'
      ORDER BY r.organization_id
      """)

    rows
  end

  defp scope_payment_inbox_deduplication do
    drop constraint(:payment_inbox, :payment_inbox_store_id_fkey)

    execute("""
    ALTER TABLE public.payment_inbox
    ADD CONSTRAINT payment_inbox_store_route_fkey
      FOREIGN KEY (organization_id, store_id)
      REFERENCES platform.payment_store_routes (organization_id, store_id)
    """)

    drop unique_index(:payment_inbox, [:store_id, :event, :external_id])
    create unique_index(:payment_inbox, [:organization_id, :store_id, :event, :external_id])
  end

  defp create_organization_branch_paths do
    execute("""
    CREATE TABLE platform.organization_branch_paths (
      organization_id bigint NOT NULL
        REFERENCES platform.organization_routes(organization_id) ON DELETE CASCADE,
      branch_id bigint NOT NULL CHECK (branch_id > 0),
      path varchar(63) NOT NULL
        CHECK (path ~ '^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$'),
      first_published_at timestamptz,
      currently_published boolean NOT NULL DEFAULT true,
      PRIMARY KEY (organization_id, branch_id),
      UNIQUE (organization_id, path)
    )
    """)

    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT SELECT, INSERT, UPDATE ON platform.organization_branch_paths TO #{role}")
  end

  defp scope_primary_publication do
    alter table("organization_routes", prefix: "platform") do
      add :primary_form_id, :bigint
    end

    create constraint("organization_routes", :organization_routes_primary_form_id_positive,
             prefix: "platform",
             check: "primary_form_id IS NULL OR primary_form_id > 0"
           )

    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT UPDATE (primary_form_id) ON platform.organization_routes TO #{role}")
  end

  defp allow_unpublished_branch_paths do
    execute(
      "ALTER TABLE platform.organization_branch_paths ALTER COLUMN first_published_at DROP NOT NULL"
    )
  end

  defp allow_unpublished_branch_path_cleanup do
    role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
    %{rows: [[role]]} = repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [role])
    execute("GRANT DELETE ON platform.organization_branch_paths TO #{role}")
  end

  defp route_client_attempts do
    execute("LOCK TABLE public.client_attempts IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.client_attempt_routes (
      state varchar(255) PRIMARY KEY,
      provider varchar(255) NOT NULL,
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE,
      attempt_id bigint NOT NULL,
      launch_hash bytea UNIQUE,
      phone_hash bytea,
      inserted_at timestamp(6) without time zone NOT NULL,
      expires_at timestamp(6) without time zone NOT NULL,
      UNIQUE (organization_id, attempt_id)
    )
    """)

    execute("""
    CREATE INDEX client_attempt_routes_phone_budget
    ON platform.client_attempt_routes (phone_hash, inserted_at) WHERE phone_hash IS NOT NULL
    """)

    execute("""
    INSERT INTO platform.client_attempt_routes
      (state, provider, organization_id, attempt_id, launch_hash, phone_hash, inserted_at, expires_at)
    SELECT a.state, a.provider, f.organization_id, a.id, a.launch_hash,
           CASE WHEN a.phone IS NOT NULL THEN sha256(convert_to(a.phone, 'UTF8')) END,
           a.inserted_at, a.expires_at
    FROM public.client_attempts a JOIN public.client_flows f ON f.id = a.flow_id
    WHERE a.expires_at > timezone('UTC', now()) OR
          a.inserted_at > timezone('UTC', now()) - INTERVAL '10 minutes'
    """)

    flush()
    runtime_role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [runtime_role])

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON platform.client_attempt_routes TO #{role}")
  end

  defp scope_invited_performers do
    alter table(:invitations, prefix: "public") do
      add :studio_performer_id, :bigint
    end

    create constraint(:invitations, :invited_performer_has_one_source,
             prefix: "public",
             check: "performer_id IS NULL OR studio_performer_id IS NULL"
           )
  end

  defp share_email_challenge_budgets do
    execute("LOCK TABLE public.email_challenges IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.email_challenge_budget (
      id uuid PRIMARY KEY,
      address_key bytea NOT NULL,
      ip_key bytea NOT NULL,
      inserted_at timestamp(6) without time zone NOT NULL
    )
    """)

    execute(
      "CREATE INDEX email_challenge_budget_address ON platform.email_challenge_budget (address_key, inserted_at)"
    )

    execute(
      "CREATE INDEX email_challenge_budget_ip ON platform.email_challenge_budget (ip_key, inserted_at)"
    )

    execute("""
    INSERT INTO platform.email_challenge_budget (id, address_key, ip_key, inserted_at)
    SELECT id, address_key, ip_key, inserted_at FROM public.email_challenges
    WHERE inserted_at > timezone('UTC', now()) - INTERVAL '10 minutes'
    """)

    flush()
    runtime_role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [runtime_role])

    execute("GRANT SELECT, INSERT, DELETE ON platform.email_challenge_budget TO #{role}")
  end

  defp coordinate_organization_storage do
    execute("SET LOCAL lock_timeout = '5s'")

    execute("""
    ALTER TABLE platform.organization_routes
      ADD COLUMN migration_error text,
      ADD COLUMN migration_checked_at timestamptz
    """)

    execute("""
    CREATE FUNCTION platform.apply_studio_v2(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE
      studio text := 'org_' || org_id;
    BEGIN
      EXECUTE format('CREATE INDEX bookings_studio_starts_at ON %I.bookings (starts_at, id)', studio);
      EXECUTE format('INSERT INTO %I.schema_migrations VALUES (2, timezone(''UTC'', now()))', studio);
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.apply_studio_v2(bigint) FROM PUBLIC")

    # The existing provisioner updates the route in the transaction that creates the
    # schema. The same migration runs before a freshly provisioned studio is visible.
    execute("""
    CREATE FUNCTION platform.upgrade_on_provision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
        PERFORM platform.apply_studio_v2(NEW.organization_id);
        NEW.schema_version := 2;
        NEW.migration_checked_at := clock_timestamp();
      END IF;
      RETURN NEW;
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.upgrade_on_provision() FROM PUBLIC")

    execute("""
    CREATE TRIGGER upgrade_on_provision BEFORE UPDATE OF source ON platform.organization_routes
    FOR EACH ROW WHEN (OLD.source = 'legacy' AND NEW.source = 'studio')
    EXECUTE FUNCTION platform.upgrade_on_provision()
    """)
  end

  defp route_shared_organization_audit do
    execute("""
    CREATE FUNCTION platform.route_shared_organization_audit() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    DECLARE
      route platform.organization_routes;
    BEGIN
      SELECT * INTO route FROM platform.organization_routes
        WHERE organization_id = NEW.organization_id FOR SHARE;
      IF route.source IS DISTINCT FROM 'studio' THEN
        RETURN NEW;
      END IF;

      EXECUTE format('INSERT INTO %I.audit_events
        (organization_id, actor_id, action, subject_id, inserted_at, branch_id, operation,
         subject_key, subject_type, initiator, changes, capture_transaction)
        SELECT ($1).organization_id, ($1).actor_id, ($1).action, ($1).subject_id,
         ($1).inserted_at, ($1).branch_id, ($1).operation, ($1).subject_key,
         ($1).subject_type, ($1).initiator, ($1).changes, ($1).capture_transaction',
        'org_' || NEW.organization_id) USING NEW;
      RETURN NULL;
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.route_shared_organization_audit() FROM PUBLIC")

    # Only capture triggers, which do not consume RETURNING, use this path.
    execute("""
    CREATE TRIGGER capture_shared_organization_audit BEFORE INSERT ON public.audit_events
    FOR EACH ROW WHEN (NEW.organization_id IS NOT NULL AND NEW.capture_transaction IS NOT NULL
      AND NEW.subject_type IN ('invitation', 'membership', 'onboarding_card',
        'onboarding_draft', 'organization', 'site_address'))
    EXECUTE FUNCTION platform.route_shared_organization_audit()
    """)
  end

  defp record_studio_migration_failures do
    execute("""
    CREATE TABLE platform.organization_migration_failures (
      organization_id bigint PRIMARY KEY
        REFERENCES platform.organization_routes(organization_id) ON DELETE CASCADE,
      reason text NOT NULL,
      checked_at timestamptz NOT NULL DEFAULT clock_timestamp()
    )
    """)

    # A failed route lock must still be reportable while that route is in use.
    execute("ALTER TABLE platform.organization_routes DROP COLUMN migration_error")
  end
end
