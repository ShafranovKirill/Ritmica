# MIX_ENV=test mix run --no-start scripts/rehearse_organization_transfer.exs
# Runs against a restored, disposable stage-four database. The Endpoint is disabled
# and Oban is manual. Only jobs created by this script are executed.
defmodule Ritmica.TransferRehearsal do
  import Ecto.Query
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures, only: [add_branch: 1, publish_site: 3]

  alias Ritmica.{
    Bookings,
    CalendarFeed,
    Customers,
    Mail,
    OrganizationMigrator,
    OrganizationSchema,
    OrganizationStorage,
    OrganizationTransfer,
    Organizations,
    Payments,
    Repo
  }

  alias Ritmica.Payments.{Attempt, Inbox, Refund, Refunds, Store, Worker, YooKassa}
  alias Ritmica.Scheduling.Journal

  @query_event [:ritmica, :repo, :query]

  defmodule PaymentStub do
    @behaviour Ritmica.Payments.Provider
    def create(kind, store, key, payload),
      do: Process.get(:payment_stub).({kind, store, key, payload})

    def fetch(kind, store, id), do: Process.get(:payment_stub).({kind, store, id})
    def event(body), do: YooKassa.event(body)
  end

  def run do
    start_rehearsal()
    revision = System.fetch_env!("RITMICA_REHEARSAL_REVISION")
    backup = System.fetch_env!("RITMICA_REHEARSAL_BACKUP")
    {:ok, :verified} = Ritmica.OrganizationCatalog.verify()
    {:ok, :ready} = ready()
    demo = demo_studios()

    report(:data, %{
      database_bytes: sql("SELECT pg_database_size(current_database())"),
      demo: demo
    })

    # A pause can be abandoned before the source changes, even when the target
    # already contains a verified copy. Keep the target for diagnosis.
    cancelled = studio("transfer-rehearsal-cancel")

    {:ok, cancel_id} =
      OrganizationTransfer.begin(cancelled.org.id, cancelled.org.slug, revision, backup)

    {:ok, _} = OrganizationTransfer.copy(cancelled.org.id, cancel_id, revision)

    {cancel_ms, {:ok, :cancelled}} =
      timed(fn -> OrganizationTransfer.cancel(cancelled.org.id, cancel_id, revision) end)

    {:ok, _} =
      Customers.create(cancelled.owner.id, cancelled.org.id, cancelled.branch.id, %{
        name: "Resume legacy",
        phone: "+79991230011"
      })

    report(:cancel_before_switch, %{milliseconds: cancel_ms, route: route(cancelled.org.id)})

    release_race(cancelled.operator.id)

    # Move the demo rows as they stood in the input backup. Use the actual
    # pre-existing subdomain when the fixture already has one.
    Enum.each(demo, fn [org, _, branch, owner, day, subdomain] ->
      baseline = p95(fn -> Journal.list(owner, org, branch, day, :week) end)

      {pause_ms, {:ok, id}} =
        timed(fn -> OrganizationTransfer.begin(org, subdomain, revision, backup) end)

      {:error, :organization_paused} = Journal.list(owner, org, branch, day, :week)
      {copy_ms, {:ok, counts}} = timed(fn -> OrganizationTransfer.copy(org, id, revision) end)

      {switch_ms, {:ok, :switched}} =
        timed(fn -> OrganizationTransfer.switch(org, id, revision) end)

      after_p95 = p95(fn -> Journal.list(owner, org, branch, day, :week) end)

      report(:demo_transfer, %{
        organization_id: org,
        begin_ms: pause_ms,
        copy_ms: copy_ms,
        switch_ms: switch_ms,
        journal_p95_before_ms: baseline,
        journal_p95_after_ms: after_p95,
        pause_ms: paused_ms(id),
        counts: counts
      })
    end)

    exercise_workflows(revision, backup)
  end

  def start_rehearsal do
    true = Mix.env() == :test
    true = String.starts_with?(System.fetch_env!("POSTGRES_DB"), "ritmica_stage4_")
    repo = Application.fetch_env!(:ritmica, Repo)
    Application.put_env(:ritmica, Repo, Keyword.put(repo, :pool, DBConnection.ConnectionPool))
    Application.put_env(:ritmica, :payment_adapters, %{"transfer_fixture" => PaymentStub})
    Application.put_env(:ritmica, :provision_dns, false)
    Application.put_env(:ritmica, :permanent_address_mode, :disabled)
    Application.put_env(:ritmica, :email_secret, "transfer rehearsal local fixture key")
    {:ok, _} = Application.ensure_all_started(:ritmica)
  end

  defp ready, do: if(Ritmica.readiness() == :ok, do: {:ok, :ready}, else: :error)

  defp release_race(operator) do
    legacy = studio("transfer-rehearsal-v1")
    legacy_id = legacy.org.id
    {:ok, 1} = OrganizationSchema.create(legacy_id)

    # Kill the executor after the transactional history write, but before its
    # route summary. A second executor must reconcile from the schema history.
    crash(fn -> OrganizationMigrator.run(batch_size: 1) end, fn query ->
      String.starts_with?(query, "UPDATE platform.organization_routes\nSET schema_version")
    end)

    [1, 2] = OrganizationMigrator.history(legacy_id)
    ["legacy", "active", 0, 1] = route(legacy_id)

    wait_for_release_lock(100)

    parent = self()

    task =
      Task.async(fn ->
        with_query_barrier(
          "UPDATE platform.organization_routes\nSET schema_version",
          parent,
          fn ->
            OrganizationMigrator.run(batch_size: 1)
          end
        )
      end)

    receive do
      {:barrier, pid} when pid == task.pid -> :ok
      {ref, result} when ref == task.ref -> raise "release stopped early: #{inspect(result)}"
    after
      10_000 -> raise "release did not reach the history checkpoint"
    end

    {create_ms, {:ok, new}} =
      timed(fn ->
        Organizations.create(
          operator,
          "transfer-rehearsal-fresh",
          %{name: "Fresh studio", slug: "transfer-rehearsal-fresh"},
          %{name: "Main", time_zone: "Europe/Moscow"}
        )
      end)

    {:error, :release_already_running} = OrganizationMigrator.run()
    send(task.pid, :continue)
    {:ok, summary} = Task.await(task, 10_000)
    ["legacy", "active", 0, 2] = route(legacy_id)
    ["studio", "active", 0, 2] = route(new.id)
    [1, 2] = OrganizationMigrator.history(new.id)

    report(:release_resume, %{
      version: 2,
      fresh_org_id: new.id,
      upgraded_org_id: legacy_id,
      create_ms: create_ms,
      summary: summary
    })
  end

  defp exercise_workflows(revision, backup) do
    s = studio("transfer-rehearsal-money")
    neighbor = studio("transfer-rehearsal-neighbor")
    org = s.org.id
    owner = s.owner.id
    operator = s.operator.id
    org_prefix = OrganizationStorage.studio_prefix(org)
    trainer = performer(s)
    second_branch = add_branch(s)
    offer(s, trainer, second_branch)
    shift(s, trainer)
    shift(s, trainer, %{}, second_branch)
    public!(s)
    {:ok, _} = Organizations.set_blocks(operator, org, [:online_booking, :payments])

    {:ok, _} = Ritmica.Publication.save_draft(owner, org, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    {:ok, calendar_url} = CalendarFeed.issue(owner, org)
    token = calendar_url |> URI.parse() |> Map.fetch!(:path) |> Path.basename(".ics")

    {:ok, store} = register_store(operator, org, "84001")
    {:ok, _} = Payments.set_store_active(operator, org, store.id, true)
    {:ok, _} = Payments.set_prepaid(owner, org, s.service.id, %{store_id: store.id})

    %{sessions: sessions} =
      series(s, trainer, [moment(s, ~T[10:00:00]), moment(s, ~T[12:00:00])], 2)

    requests = Enum.map(sessions, &%{branch_id: s.branch.id, session_id: &1.id})
    contact = %{name: "Rehearsal", phone: "+79991230000"}
    {:ok, checkout} = Bookings.public_book(s.org.slug, "transfer-hold", contact, requests)
    attempt = Repo.get_by!(Attempt, reference: checkout.payment_reference)

    {:ok, calendar_before} = CalendarFeed.render(token)
    true = String.contains?(calendar_before, "BEGIN:VEVENT")

    old_host = s.org.slug <> ".ritmica.local"
    form = fn -> request(old_host, :get, "/form") end
    %{status: 200, resp_body: old_form} = form.()
    form_version = get_in(Jason.decode!(old_form), ["data", "version"])
    true = is_integer(form_version)

    form_p95 =
      p95(fn ->
        %{status: 200} = form.()
        {:ok, :form}
      end)

    old_message_id = seed_mail(org, owner)

    payload = %{
      "id" => "transfer-payment",
      "status" => "succeeded",
      "test" => true,
      "recipient" => %{"account_id" => store.account_ref},
      "amount" => YooKassa.amount(attempt.amount_minor, attempt.currency),
      "metadata" => %{"ritmica_attempt" => attempt.reference}
    }

    webhook = fn ->
      Payments.webhook(store.webhook_token, %{
        "type" => "notification",
        "event" => "payment.succeeded",
        "object" => %{"id" => payload["id"]}
      })
    end

    {:ok, _} =
      Payments.webhook(store.webhook_token, %{
        "type" => "notification",
        "event" => "payment.waiting_for_capture",
        "object" => %{"id" => payload["id"]}
      })

    {begin_ms, {:ok, id}} =
      timed(fn -> OrganizationTransfer.begin(org, s.org.slug, revision, backup) end)

    %{status: 503} = unavailable = form.()
    ["5"] = Plug.Conn.get_resp_header(unavailable, "retry-after")
    {:error, :organization_paused} = Bookings.public_book(s.org.slug, "later", contact, requests)

    {:error, %Postgrex.Error{postgres: %{code: :object_not_in_prerequisite_state}}} =
      Repo.query(
        "UPDATE public.bookings SET updated_at = updated_at WHERE organization_id = $1",
        [org]
      )

    {:ok, _} = webhook.()
    {:ok, :duplicate} = webhook.()

    [inbox_id] =
      List.flatten(
        sql(
          "SELECT id FROM public.payment_inbox WHERE organization_id = $1 AND event = 'payment.succeeded'",
          [org]
        )
      )

    inbox_job =
      Repo.one!(
        from(j in Oban.Job,
          where:
            j.args["kind"] == "inbox" and
              j.args["organization_id"] == ^org and j.args["id"] == ^inbox_id
        )
      )

    isolate_job(inbox_job, "stage4_payment")

    %{success: 0, snoozed: 1, failure: 0} =
      Oban.drain_queue(queue: "stage4_payment", with_safety: false)

    %{state: "scheduled", scheduled_at: next_payment_run, meta: %{"snoozed" => 1}} =
      Repo.reload!(inbox_job)

    {:ok, legacy_delivery_id} = Mail.from_message_id(old_message_id)
    {:ok, :queued} = Mail.report_delivery(legacy_delivery_id, "fixture-postbox", "delivered")
    {:ok, :queued} = Mail.report_delivery(legacy_delivery_id, "fixture-postbox", "delivered")

    crash(fn -> OrganizationTransfer.copy(org, id, revision) end, fn query ->
      String.starts_with?(query, "INSERT INTO #{org_prefix}.bookings")
    end)

    [["paused"]] =
      sql("SELECT phase FROM platform.organization_transfers WHERE id = $1::text::uuid", [id])

    [[0]] = sql("SELECT count(*) FROM #{org_prefix}.bookings")

    parent = self()

    copy_task =
      Task.async(fn ->
        with_query_barrier("INSERT INTO #{org_prefix}.bookings", parent, fn ->
          timed(fn -> OrganizationTransfer.copy(org, id, revision) end)
        end)
      end)

    receive do
      {:barrier, pid} when pid == copy_task.pid -> :ok
    after
      10_000 -> raise "copy did not reach the booked rows"
    end

    {:error, :transfer_already_running} = OrganizationTransfer.copy(org, id, revision)

    {neighbor_ms, {:ok, _}} =
      timed(fn ->
        Customers.create(neighbor.owner.id, neighbor.org.id, neighbor.branch.id, %{
          name: "Neighbor active",
          phone: "+79991230022"
        })
      end)

    {:ok, :duplicate} = webhook.()
    send(copy_task.pid, :continue)
    {copy_ms, {:ok, copy_report}} = Task.await(copy_task, 30_000)

    crash(fn -> OrganizationTransfer.switch(org, id, revision) end, fn query ->
      String.starts_with?(query, "UPDATE platform.organization_transfers\nSET phase = 'switched'")
    end)

    ["legacy", "paused", 0, nil] = route(org)

    # Lose the client before it gets the already committed result.
    crash(fn -> OrganizationTransfer.switch(org, id, revision) end, fn query ->
      String.downcase(query) == "commit"
    end)

    ["studio", "active", 1, 2] = route(org)
    {:ok, :switched} = OrganizationTransfer.switch(org, id, revision)
    {:ok, :duplicate} = webhook.()

    {:error, %Postgrex.Error{postgres: %{code: :object_not_in_prerequisite_state}}} =
      Repo.query(
        "UPDATE public.bookings SET updated_at = updated_at WHERE organization_id = $1",
        [org]
      )

    {:ok, ^calendar_before} = CalendarFeed.render(token)
    %{status: 200, resp_body: new_form} = form.()
    ^form_version = get_in(Jason.decode!(new_form), ["data", "version"])
    {:ok, ^checkout} = Bookings.public_book(s.org.slug, "transfer-hold", contact, requests)

    # A new business change commits before an executor exits. The incident route
    # must stay on the new schema, where this write can be reconciled.
    crash(
      fn ->
        Customers.create(owner, org, s.branch.id, %{
          name: "Recovery marker",
          phone: "+79991230042"
        })
      end,
      fn query -> String.downcase(query) == "commit" end
    )

    {incident_ms, {:ok, :paused}} =
      timed(fn -> OrganizationTransfer.pause_after_switch(org, id, revision) end)

    {:error, :invalid_checkpoint} = OrganizationTransfer.cancel(org, id, revision)
    next_customer_id = copy_report.sequences["customers_id_seq"]

    [[^next_customer_id]] =
      sql("SELECT id FROM #{org_prefix}.customers WHERE name = 'Recovery marker'")

    [[0]] =
      sql(
        "SELECT count(*) FROM public.customers WHERE organization_id = $1 AND name = 'Recovery marker'",
        [org]
      )

    %{status: 503} = form.()
    save_recovery_checkpoint()

    {reopen_ms, {:ok, :resumed}} =
      timed(fn ->
        OrganizationTransfer.resume_after_reconciliation(
          org,
          id,
          revision,
          "rehearsal: ledger and marker verified"
        )
      end)

    Process.put(:payment_stub, fn
      {:payment, %{account_ref: "84001"}, "transfer-payment"} ->
        {:ok, payload}

      {:refund, %{account_ref: "84001"}, _, data} ->
        {:ok,
         %{
           "id" => "transfer-refund",
           "status" => "succeeded",
           "payment_id" => data["payment_id"],
           "amount" => data["amount"],
           "metadata" => data["metadata"]
         }}
    end)

    scheduled_wait = max(0, DateTime.diff(next_payment_run, DateTime.utc_now(), :millisecond))
    Process.sleep(scheduled_wait + 100)

    {settlement_ms, %{success: 1, snoozed: 0, failure: 0}} =
      timed(fn ->
        Oban.drain_queue(
          queue: "stage4_payment",
          with_safety: false,
          with_scheduled: DateTime.utc_now()
        )
      end)

    %{state: "completed", completed_at: payment_completed} = Repo.reload!(inbox_job)
    :ok = Worker.perform(%{inbox_job | args: Map.delete(inbox_job.args, "organization_id")})
    %{status: :succeeded} = Repo.get!(Attempt, attempt.id, prefix: org_prefix)

    1 =
      Repo.aggregate(
        from(i in Inbox, where: i.organization_id == ^org and i.event == "payment.succeeded"),
        :count
      )

    [report_job] =
      Repo.all(
        from(j in Oban.Job,
          where:
            j.worker == "Ritmica.Mail.ReportWorker" and
              j.args["organization_id"] == ^org
        )
      )

    isolate_job(report_job, "stage4_mail")

    %{success: 1, snoozed: 0, failure: 0} =
      Oban.drain_queue(queue: "stage4_mail", with_safety: false)

    :ok = Mail.ReportWorker.perform(report_job)

    [["delivered", "fixture-postbox"]] =
      sql(
        "SELECT status, email_postbox_id FROM #{org_prefix}.notification_deliveries WHERE id = $1",
        [legacy_delivery_id]
      )

    new_key = {org, legacy_delivery_id}
    {:ok, ^new_key} = Mail.from_message_id(Mail.message_id(new_key))

    {:ok, replacement} = register_store(operator, org, "84002")
    {:ok, _} = Payments.set_store_active(operator, org, replacement.id, true)

    [%{booking_id: booking_id} | _] =
      OrganizationStorage.run(org, fn -> {:ok, Payments.shares(attempt)} end) |> elem(1)

    {:ok, refund} =
      Refunds.decide(owner, org, "transfer-partial-refund", booking_id, 10_000, "fixture")

    refund_job =
      Repo.one!(
        from(j in Oban.Job,
          where:
            j.args["kind"] == "refund" and
              j.args["organization_id"] == ^org and j.args["id"] == ^refund.id
        )
      )

    :ok = Worker.perform(refund_job)
    %{status: :succeeded, amount_minor: 10_000} = Repo.get!(Refund, refund.id, prefix: org_prefix)
    %Store{id: replacement_id} = replacement
    %{store_id: historical_store} = Repo.get!(Attempt, attempt.id, prefix: org_prefix)
    true = historical_store == store.id and replacement_id != historical_store

    report(:workflow, %{
      organization_id: org,
      run_id: id,
      begin_ms: begin_ms,
      copy_ms: copy_ms,
      pause_ms: paused_ms(id),
      neighbor_write_ms: neighbor_ms,
      settlement_ms: settlement_ms,
      inbox_age_at_settlement_ms:
        DateTime.diff(payment_completed, inbox_job.inserted_at, :millisecond),
      inbox_late_after_snooze_ms:
        DateTime.diff(payment_completed, next_payment_run, :millisecond),
      incident_pause_ms: incident_ms,
      reopen_ms: reopen_ms,
      refund_minor: 10_000,
      form_p95_before_ms: form_p95,
      form_p95_after_ms:
        p95(fn ->
          %{status: 200} = form.()
          {:ok, :form}
        end),
      counts: copy_report
    })
  end

  defp isolate_job(job, queue) do
    {1, _} = Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id), set: [queue: queue])
  end

  defp save_recovery_checkpoint do
    case System.get_env("RITMICA_REHEARSAL_RECOVERY_FILE") do
      nil ->
        :ok

      file ->
        container = System.fetch_env!("RITMICA_REHEARSAL_DB_CONTAINER")
        database = System.fetch_env!("POSTGRES_DB")

        {elapsed, {data, 0}} =
          timed(fn ->
            System.cmd("docker", ["exec", container, "pg_dump", "-U", "postgres", "-Fc", database])
          end)

        File.open!(file, [:write, :binary], fn device ->
          File.chmod!(file, 0o600)
          IO.binwrite(device, data)
        end)

        report(:recovery_dump, %{dump_ms: elapsed, bytes: byte_size(data)})
    end
  end

  defp register_store(operator, org, ref) do
    Payments.register_store(operator, org, %{
      provider: "transfer_fixture",
      account_ref: ref,
      mode: :test,
      secret_ref: "RITMICA_PAYMENT_SECRET_REHEARSAL_UNSET"
    })
  end

  defp seed_mail(org, owner) do
    {:ok, delivery} =
      OrganizationStorage.for_account(owner, org, :manage, fn context, _ ->
        Repo.with_organization(context, fn ->
          {:ok, _} = Ritmica.Audit.record(owner, org, "rehearsal.mail_fixture")
          # A legacy staff invitation links the mail to a shared invitation.
          recipient = Ritmica.TestFixtures.account("Legacy invitee")
          {:ok, invitation} = Ritmica.Identity.invite(owner, org, recipient.id, :owner, [])

          {:ok, delivery} =
            Mail.enqueue(
              :staff_invitation,
              invitation.id,
              "fixture@example.test",
              "Fixture",
              "Fixture",
              "<p>Fixture</p>"
            )

          Repo.update(Ecto.Changeset.change(delivery, status: "accepted", email_payload: nil))
        end)
      end)

    Mail.message_id(delivery.id)
  end

  defp demo_studios do
    sql("""
    SELECT o.id, (SELECT count(*) FROM public.bookings v WHERE v.organization_id = o.id),
      b.id, m.account_id,
      coalesce((SELECT max(v.starts_at)::date FROM public.bookings v WHERE v.branch_id = b.id), CURRENT_DATE),
      coalesce((SELECT split_part(a.host, '.', 1) FROM public.site_addresses a
        WHERE a.organization_id = o.id AND a.kind = 'subdomain' AND a."primary" LIMIT 1), o.slug)
    FROM public.organizations o
    JOIN public.branches b ON b.organization_id = o.id AND b."default"
    JOIN LATERAL (SELECT account_id FROM public.memberships
      WHERE organization_id = o.id AND role = 'owner' AND revoked_at IS NULL
      ORDER BY id LIMIT 1) m ON true
    WHERE o.slug NOT LIKE 'transfer-rehearsal-%'
    ORDER BY 2, o.id
    """)
  end

  defp request(host, method, path) do
    conn = Plug.Test.conn(method, path)
    RitmicaWeb.Endpoint.call(%{conn | host: host}, [])
  end

  defp crash(fun, match_query?) do
    {pid, ref} =
      spawn_monitor(fn ->
        attach(fn query -> if match_query?.(query), do: Process.exit(self(), :kill) end, fun)
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, :killed} ->
        :ok

      {:DOWN, ^ref, :process, ^pid, reason} ->
        raise "fault missed its checkpoint: #{inspect(reason)}"
    after
      30_000 -> raise "executor did not reach the fault"
    end

    :telemetry.detach({__MODULE__, pid})
  end

  defp wait_for_release_lock(0), do: raise("release lock did not clear after exit")

  defp wait_for_release_lock(attempts) do
    case sql("SELECT pg_try_advisory_xact_lock(17383, 1)") do
      [[true]] ->
        :ok

      [[false]] ->
        Process.sleep(10)
        wait_for_release_lock(attempts - 1)
    end
  end

  defp with_query_barrier(prefix, parent, fun) do
    attach(
      fn query ->
        if String.starts_with?(query, prefix) and is_nil(Process.get(:barrier_reached)) do
          Process.put(:barrier_reached, true)
          send(parent, {:barrier, self()})

          receive do
            :continue -> :ok
          after
            10_000 -> raise "barrier timed out"
          end
        end
      end,
      fun
    )
  end

  defp attach(callback, fun) do
    pid = self()
    id = {__MODULE__, pid}

    :ok = :telemetry.attach(id, @query_event, &__MODULE__.observe/4, {pid, callback})

    try do
      fun.()
    after
      :telemetry.detach(id)
    end
  end

  def observe(_event, _time, %{query: query, result: {:ok, _}}, {pid, callback})
      when pid == self(),
      do: callback.(query)

  def observe(_, _, _, _), do: :ok

  defp sql(query, params \\ []), do: Repo.query!(query, params).rows
  defp timed(fun), do: :timer.tc(fun, :millisecond)

  defp p95(fun) do
    results =
      for _ <- 1..30 do
        {elapsed, {:ok, _}} = :timer.tc(fun, :microsecond)
        elapsed / 1_000
      end

    results |> Enum.sort() |> Enum.at(28)
  end

  defp route(org) do
    [route] =
      sql(
        "SELECT source, state, generation, schema_version FROM platform.organization_routes WHERE organization_id = $1",
        [org]
      )

    route
  end

  defp paused_ms(id) do
    [[ms]] =
      sql(
        """
        SELECT floor(extract(epoch FROM opened_at - paused_at) * 1000)::bigint
        FROM platform.organization_transfers WHERE id = $1::text::uuid
        """,
        [id]
      )

    ms
  end

  defp report(event, data) do
    IO.puts(Jason.encode!(%{event: event, data: data}))
  end
end

Ritmica.TransferRehearsal.run()
