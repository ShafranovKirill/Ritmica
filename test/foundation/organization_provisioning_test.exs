defmodule Ritmica.OrganizationProvisioningTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Ecto.Query

  alias Ritmica.{
    OrganizationMigrator,
    OrganizationSchemaFixture,
    OrganizationStorage,
    Organizations,
    SiteAddresses
  }

  alias Ritmica.Organizations.{Branch, Onboarding, Organization}
  alias Ritmica.SiteAddresses.PermanentCheck

  defmodule Verifier do
    def verify(address), do: Process.get({__MODULE__, address.id}, :ok)
  end

  setup do
    previous = Application.get_env(:ritmica, :permanent_address_verifier)
    Application.put_env(:ritmica, :permanent_address_verifier, Verifier)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :permanent_address_verifier, previous),
        else: Application.delete_env(:ritmica, :permanent_address_verifier)
    end)
  end

  test "a cabin without booking uses its own schema and keeps its permanent address" do
    operator = operator()
    draft = draft(operator, "first")
    password = "temporary owner password"

    assert {:ok, result} =
             Onboarding.finish_wizard(
               operator.id,
               draft.id,
               draft.revision,
               %{"subdomain" => "FIRST-STUDIO"},
               password
             )

    org = result.organization_id

    assert {:ok, ^result} =
             Onboarding.finish_wizard(
               operator.id,
               draft.id,
               draft.revision,
               %{"subdomain" => " first-studio "},
               "another ignored password"
             )

    assert {:error, :idempotency_conflict} =
             Onboarding.finish_wizard(
               operator.id,
               draft.id,
               draft.revision,
               %{"subdomain" => "second-studio"},
               password
             )

    assert {:error, :idempotency_conflict} =
             Onboarding.finish_wizard(operator.id, draft.id, draft.revision, %{
               "subdomain" => "first-studio"
             })

    assert {:error, :not_found} = Onboarding.get(operator().id, draft.id)
    assert %{enabled_blocks: []} = Repo.get!(Organization, org)
    assert %{permanent: true, host: host, verified_at: nil} = addr = SiteAddresses.permanent(org)
    assert result.host == host
    assert_enqueued(worker: PermanentCheck, args: %{address_id: addr.id})
    refute_enqueued(worker: Ritmica.SiteAddresses.RegRu, args: %{address_id: addr.id})

    prefix = OrganizationStorage.studio_prefix(org)

    assert %{organization_id: ^org, name: "Main"} =
             Repo.get!(Branch, result.branch_id, prefix: prefix)

    refute Repo.exists?(from(b in Branch, where: b.organization_id == ^org))

    assert OrganizationMigrator.history(org) == Enum.to_list(1..OrganizationMigrator.target())

    assert {:error, :permanent_address} =
             SiteAddresses.change_subdomain(operator.id, org, "another")

    assert {:error, _} =
             Repo.query(
               "UPDATE public.site_addresses SET host = 'other.example.test' WHERE id = $1",
               [addr.id],
               mode: :savepoint
             )

    assert {:error, _} =
             Repo.query("DELETE FROM public.site_addresses WHERE id = $1", [addr.id],
               mode: :savepoint
             )

    assert {:error, :address_unavailable} = SiteAddresses.validate_subdomain("first-studio")
  end

  test "a failed confirmation rolls back the address, schema and jobs and keeps the draft reusable" do
    operator = operator()
    draft = draft(operator, "retry")
    previous_jobs = all_enqueued(worker: PermanentCheck)

    assert {:error, :weak_password} =
             Onboarding.finish_wizard(
               operator.id,
               draft.id,
               draft.revision,
               %{"subdomain" => "retry-studio"},
               "short"
             )

    assert {:ok, ^draft} = Onboarding.get(operator.id, draft.id)
    assert {:ok, _} = SiteAddresses.validate_subdomain("retry-studio")
    assert {:ok, []} = Organizations.list_for_operator(operator.id)
    assert previous_jobs == all_enqueued(worker: PermanentCheck)

    assert {:ok, %{host: "retry-studio.ritmica.local"}} =
             Onboarding.finish_wizard(operator.id, draft.id, draft.revision, %{
               "subdomain" => "retry-studio"
             })
  end

  test "rechecks deduplicate, keep the last success and ignore obsolete jobs" do
    operator = operator()
    draft = draft(operator, "check")

    assert {:ok, %{organization_id: org}} =
             Onboarding.finish_wizard(
               operator.id,
               draft.id,
               draft.revision,
               %{},
               "owner password for checks"
             )

    assert {:ok, token} =
             Ritmica.Workplace.password_login(
               "check-owner@example.test",
               "owner password for checks",
               "staff"
             )

    assert {:ok, %{account_id: owner}} = Ritmica.Workplace.authenticate(token, "staff")
    address = SiteAddresses.permanent(org)
    job = Repo.get!(Oban.Job, address.check_job_id)

    assert {:ok, :already_queued} = PermanentCheck.request(owner, org, :owner)
    assert {:error, :forbidden} = PermanentCheck.request(account().id, org, :owner)

    Process.put({Verifier, address.id}, {:retry, :dns_pending})
    assert {:error, :dns_pending} = PermanentCheck.perform(%{job | attempt: 1})
    assert %{check_reason: "dns_pending", verified_at: nil} = Repo.reload!(address)

    Process.put({Verifier, address.id}, :ok)
    assert :ok = PermanentCheck.perform(%{job | attempt: 2})
    assert %{check_reason: nil, verified_at: verified} = current = Repo.reload!(address)
    assert %DateTime{} = verified

    assert {:ok, _} = Organizations.set_blocks(operator.id, org, [:online_booking])
    assert {:ok, _} = Organizations.set_catalog_public(operator.id, org, true)

    assert {:ok, %{booking: true, published: false, link: nil}} =
             PermanentCheck.summary(owner, org, :owner)

    assert {:ok, page} = Ritmica.Publication.save_draft(owner, org, %{})
    assert {:ok, _} = Ritmica.Publication.mark_ready(owner, org, page.revision)
    assert {:ok, _} = Ritmica.Publication.publish(owner, org, page.revision, "check-root")
    expected = "https://#{address.host}/"

    assert {:ok, %{published: true, link: ^expected}} =
             PermanentCheck.summary(owner, org, :owner)

    Process.put({Verifier, address.id}, {:conflict, :tls_invalid})
    assert :ok = PermanentCheck.perform(%{job | id: job.id + 1, attempt: 3})
    assert :ok = PermanentCheck.perform(%{job | attempt: 1})
    assert Repo.reload!(address) == current
    assert :ok = PermanentCheck.perform(%{job | attempt: 3})

    assert %{
             check_reason: "tls_invalid",
             verified_at: ^verified,
             dns: :verified,
             https: :verified
           } =
             Repo.reload!(address)

    %{host: host} = address
    nonce = Ritmica.Workplace.random_token()

    %Plug.Conn{} = request = Plug.Test.conn(:get, "/.well-known/ritmica-address?nonce=#{nonce}")

    assert %{status: 204, resp_body: ""} =
             conn =
             RitmicaWeb.Endpoint.call(%{request | host: host}, [])

    assert [proof] = Plug.Conn.get_resp_header(conn, "x-ritmica-address-proof")
    assert byte_size(proof) == 43
    absent = %{request | host: "unknown.ritmica.local"}
    assert %{status: 404} = RitmicaWeb.Endpoint.call(absent, [])
  end

  test "fresh provisioning matches an upgraded schema and refuses an existing legacy studio" do
    operator = operator()
    legacy = business(operator, "legacy-structure")

    assert {:error, %Postgrex.Error{postgres: %{code: :check_violation}}} =
             Repo.query("SELECT platform.provision_studio($1)", [legacy.org.id], mode: :savepoint)

    assert {:ok, 1} = OrganizationSchemaFixture.create(legacy.org.id)
    target = OrganizationMigrator.target()
    assert {:ok, %{errors: errors}} = OrganizationMigrator.run()
    assert errors == %{}
    draft = draft(operator, "new-structure")

    assert {:ok, %{organization_id: org}} =
             Onboarding.finish_wizard(operator.id, draft.id, draft.revision, %{})

    old_prefix = OrganizationStorage.studio_prefix(legacy.org.id)
    new_prefix = OrganizationStorage.studio_prefix(org)
    assert OrganizationMigrator.history(legacy.org.id) == Enum.to_list(1..target)
    assert OrganizationMigrator.history(org) == Enum.to_list(1..target)
    assert_storage_maps(new_prefix)
    assert local_catalog(old_prefix, legacy.org.id) == local_catalog(new_prefix, org)
  end

  test "the runtime login can provision but cannot execute general DDL or rewrite routes" do
    actor = operator()
    Repo.query!("CREATE ROLE ritmica_provision_test")
    Repo.query!("GRANT USAGE ON SCHEMA public, platform TO ritmica_provision_test")

    Repo.query!(
      "GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO ritmica_provision_test"
    )

    Repo.query!("GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO ritmica_provision_test")

    Repo.query!(
      "GRANT SELECT, UPDATE (lock_placeholder) ON platform.organization_routes TO ritmica_provision_test"
    )

    Repo.query!(
      "GRANT SELECT, INSERT ON platform.organization_branch_paths TO ritmica_provision_test"
    )

    assert %{rows: [[false, false]]} =
             Repo.query!("""
             SELECT has_function_privilege('ritmica_provision_test', 'platform.provision_studio(bigint)', 'EXECUTE'),
                    has_database_privilege('ritmica_provision_test', current_database(), 'CREATE')
             """)

    Repo.query!(
      "GRANT EXECUTE ON FUNCTION platform.provision_studio(bigint) TO ritmica_provision_test"
    )

    Repo.query!("SET LOCAL SESSION AUTHORIZATION ritmica_provision_test")

    assert {:ok, org} =
             Organizations.create(actor.id, "role", %{name: "Role", slug: "runtime-role"}, %{
               name: "Main",
               time_zone: "Europe/Moscow"
             })

    assert {:ok, [%{name: "Main"}]} = Organizations.branches_for_operator(actor.id, org.id)

    prefix = OrganizationStorage.studio_prefix(org.id)

    assert %{num_rows: 1} =
             Repo.query!(
               "INSERT INTO #{prefix}.availability_scopes (organization_id) VALUES ($1)",
               [org.id]
             )

    assert %{rows: [[true, false, false, true]]} =
             Repo.query!(
               """
               SELECT has_schema_privilege(current_user, $1, 'USAGE'),
                      has_schema_privilege(current_user, $1, 'CREATE'),
                      has_table_privilege(current_user, $1 || '.schema_migrations', 'UPDATE'),
                      has_table_privilege(current_user, $1 || '.branch_map_previews', 'INSERT')
               """,
               [prefix]
             )

    assert {:error, %Postgrex.Error{postgres: %{code: :insufficient_privilege}}} =
             Repo.query(
               "UPDATE platform.organization_routes SET schema_version = 10 WHERE organization_id = $1",
               [org.id],
               mode: :savepoint
             )
  end

  defp local_catalog(prefix, org) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT 'column', table_name, column_name,
            concat_ws('|', udt_schema, udt_name, is_nullable, column_default)
          FROM information_schema.columns WHERE table_schema = $1
        UNION ALL
        SELECT 'index', tablename, indexname, indexdef FROM pg_indexes WHERE schemaname = $1
        UNION ALL
        SELECT 'constraint', c.relname, x.conname, pg_get_constraintdef(x.oid)
          FROM pg_constraint x JOIN pg_class c ON c.oid = x.conrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = $1
        UNION ALL
        SELECT 'trigger', c.relname, t.tgname, pg_get_triggerdef(t.oid)
          FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace WHERE NOT t.tgisinternal AND n.nspname = $1
        UNION ALL
        SELECT 'function', p.proname, '', pg_get_functiondef(p.oid)
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = $1
        """,
        [prefix]
      )

    for [kind, table, name, definition] <- rows, into: MapSet.new() do
      definition = String.replace(definition, prefix, "org_schema")

      definition =
        if name == "studio_owner" or
             (table == "journal_windows" and
                String.starts_with?(definition, "CHECK ((organization_id = ")),
           do: String.replace(definition, " = #{org}", " = ORGANIZATION"),
           else: definition

      {kind, table, name, definition}
    end
  end

  defp draft(operator, name) do
    {:ok, draft} = Onboarding.start(operator.id)

    {:ok, draft} =
      Onboarding.save_wizard(operator.id, draft.id, draft.revision, 1, :next, %{
        "name" => name,
        "contact_name" => "Contact",
        "email" => "office@example.test"
      })

    {:ok, draft} =
      Onboarding.save_wizard(operator.id, draft.id, draft.revision, 2, :next, %{
        "branch_name" => "Main",
        "time_zone" => "Europe/Moscow",
        "owner_name" => "Owner",
        "owner_email" => "#{name}-owner@example.test"
      })

    draft
  end

  defp assert_storage_maps(prefix) do
    ownership =
      File.stream!("development/modularity/02/tables.txt")
      |> Enum.map(fn line ->
        [_, table] = String.split(line)
        table
      end)

    storage = File.stream!("priv/organization_storage/tables.tsv") |> Enum.map(&String.split/1)

    shared =
      Repo.query!(
        "SELECT schemaname || '.' || tablename FROM pg_tables WHERE schemaname IN ('public','platform')"
      ).rows
      |> List.flatten()

    local =
      Repo.query!("SELECT tablename FROM pg_tables WHERE schemaname = $1", [prefix]).rows
      |> List.flatten()

    assert Enum.sort(ownership) == Enum.sort(shared)

    assert Enum.sort(Enum.map(storage, &hd/1)) ==
             Enum.sort(Enum.map(shared, &List.last(String.split(&1, "."))))

    expected = for [table, kind, _] <- storage, kind in ["studio", "split"], do: table
    assert Enum.sort(["schema_migrations" | expected]) == Enum.sort(local)
  end
end
