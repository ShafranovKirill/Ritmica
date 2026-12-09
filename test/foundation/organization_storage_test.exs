defmodule Ritmica.OrganizationStorageTest do
  use Ritmica.DataCase, async: false

  import Ecto.Query
  import Phoenix.ConnTest, only: [json_response: 2]

  alias Ritmica.{
    Audit,
    Bookings,
    CalendarFeed,
    Catalog,
    Customers,
    DataExchange,
    Notifications,
    OrganizationSchema,
    OrganizationStorage,
    Organizations,
    Payments,
    Publication,
    Scheduling,
    SiteAddresses,
    Undo
  }

  alias Ritmica.Identity.Membership
  alias Ritmica.Notifications.{Delivery, Worker}
  alias Ritmica.Organizations.Branch
  alias Ritmica.Scheduling.{Journal, Projection}
  alias Ritmica.SchedulingFixtures

  defmodule BranchWithOrganization do
    use Ecto.Schema

    schema "branches" do
      belongs_to(:organization, Ritmica.Organizations.Organization)
    end
  end

  defmodule DeliveryAdapter do
    @behaviour Notifications

    @impl true
    def send(:sms, message) do
      Kernel.send(self(), {:studio_delivery, message})
      {:delivered, "fixture-delivery"}
    end

    @impl true
    def status(:sms, _, "fixture-delivery"), do: :delivered
  end

  test "branch entry point preserves legacy storage and isolates identical local IDs" do
    operator = operator()
    first = business(operator, "storage-one")
    second = business(operator, "storage-two")

    assert {:ok, [%{name: "Main"}]} = Organizations.list_branches(first.owner.id, first.org.id)
    assert {:ok, %{id: 1}} = provision(first, "North")
    assert {:ok, %{id: 1}} = provision(second, "South")

    assert {:ok, [%{id: 1, name: "North"}]} =
             Organizations.list_branches(first.owner.id, first.org.id)

    assert {:ok, [%{id: 1, name: "South"}]} =
             Organizations.list_branches(second.owner.id, second.org.id)

    assert {:error, :forbidden} = Organizations.list_branches(first.owner.id, second.org.id)
    assert {:error, :organization_required} = Organizations.list_branches(first.owner.id, nil)

    assert {:ok, member_id} =
             OrganizationStorage.for_account(first.owner.id, first.org.id, :member, fn context,
                                                                                       member ->
               shared = OrganizationStorage.shared_prefix()

               branch =
                 from(b in BranchWithOrganization,
                   join: m in Membership,
                   prefix: ^shared,
                   on: m.organization_id == b.organization_id and m.id == ^member.id
                 )
                 |> then(&OrganizationStorage.scope(context, &1))
                 |> Repo.one!()
                 |> Repo.preload(:organization, prefix: shared)

               assert branch.organization.id == first.org.id

               assert %{rows: [["North"]]} =
                        Repo.query!(
                          "SELECT name FROM #{OrganizationStorage.prefix(context)}.branches WHERE id = $1",
                          [1]
                        )

               {:ok, member.id}
             end)

    assert is_integer(member_id)
  end

  test "scheduled cleanup skips shared business tables after the last legacy route moves" do
    studio = business(operator(), "storage-cleanup")
    prefix = OrganizationStorage.studio_prefix(studio.org.id)
    handler = {__MODULE__, self()}

    :telemetry.attach(
      handler,
      Repo.config()[:telemetry_prefix] ++ [:query],
      &__MODULE__.report_cleanup_query/4,
      {self(), prefix}
    )

    try do
      assert :ok = Undo.Prune.perform(%Oban.Job{})
      assert :ok = Publication.MediaPrune.perform(%Oban.Job{})
      assert_received {:cleanup_query, "undo_receipts", false}
      assert_received {:cleanup_query, "booking_media", false}

      assert {:ok, _} = provision(studio, "North")
      assert :ok = Undo.Prune.perform(%Oban.Job{})
      assert :ok = Publication.MediaPrune.perform(%Oban.Job{})
      assert_received {:cleanup_query, "undo_receipts", true}
      assert_received {:cleanup_query, "booking_media", true}
      refute_received {:cleanup_query, _, false}
    after
      :telemetry.detach(handler)
    end
  end

  def report_cleanup_query(_event, _measurements, %{source: table, query: sql}, {pid, prefix})
      when table in ["undo_receipts", "booking_media"] do
    send(pid, {:cleanup_query, table, String.contains?(sql, ~s("#{prefix}"."#{table}"))})
  end

  def report_cleanup_query(_event, _measurements, _metadata, _config), do: :ok

  test "receipt cleanup leaves a paused legacy organization intact" do
    operator = operator()
    paused = business(operator, "storage-paused-cleanup")
    active = business(operator, "storage-active-cleanup")
    expired_at = DateTime.add(DateTime.utc_now(), -60)

    for studio <- [paused, active] do
      assert {:ok, _} =
               Undo.run(studio.owner.id, studio.org.id, :branch, studio.branch.id, fn ->
                 Organizations.update_branch(studio.owner.id, studio.org.id, studio.branch.id, %{
                   name: "Renamed"
                 })
               end)

      assert {1, _} =
               Repo.update_all(from(r in Undo, where: r.organization_id == ^studio.org.id),
                 set: [expires_at: expired_at]
               )
    end

    set_route(paused.org.id, state: "paused")

    assert :ok = Undo.Prune.perform(%Oban.Job{})
    assert Repo.exists?(from(r in Undo, where: r.organization_id == ^paused.org.id))
    refute Repo.exists?(from(r in Undo, where: r.organization_id == ^active.org.id))

    assert {:ok, _} =
             Undo.run(active.owner.id, active.org.id, :branch, active.branch.id, fn ->
               Organizations.update_branch(active.owner.id, active.org.id, active.branch.id, %{
                 name: "Open"
               })
             end)
  end

  test "public branch forms write visits into the matching studio journal with overlapping IDs" do
    operator = operator()
    north = published_studio(operator, "scope-public-north", "North pilates")
    south = published_studio(operator, "scope-public-south", "South yoga")
    assert north.branch.id == south.branch.id
    assert north.service.id == south.service.id
    assert north.path == south.path

    for studio <- [north, south] do
      root = Plug.Test.conn(:get, "/") |> public_request(studio)

      assert %{"data" => %{"preselection" => %{"branch_id" => 1}, "catalog" => catalog}} =
               json_response(root, 200)

      assert [%{"service" => %{"name" => name}}] = catalog["offerings"]
      assert name == studio.service.name

      request =
        Plug.Test.conn(:post, "/#{studio.path}/bookings", %{
          "name" => "Guest",
          "phone" => "+79995551234",
          "requests" => [
            %{
              "branch_id" => studio.branch.id,
              "service_id" => studio.service.id,
              "performer_id" => studio.performer.id,
              "starts_at" => DateTime.to_iso8601(SchedulingFixtures.moment(studio, ~T[10:00:00]))
            }
          ]
        })
        |> Plug.Conn.put_req_header("idempotency-key", "public-booking")

      result = request |> public_request(studio) |> json_response(200)
      assert result == request |> public_request(studio) |> json_response(200)

      assert {:ok, [%{booking: booking}]} =
               Journal.list(studio.owner.id, studio.org.id, studio.branch.id, studio.day, :list)

      assert booking.organization_id == studio.org.id
      assert booking.id == 1
      assert booking.terms["service_name"] == name
    end
  end

  test "notification jobs deliver to the correct studio when local delivery IDs match" do
    previous_adapter = Application.get_env(:ritmica, :notification_adapter)
    Application.put_env(:ritmica, :notification_adapter, DeliveryAdapter)

    on_exit(fn ->
      if previous_adapter,
        do: Application.put_env(:ritmica, :notification_adapter, previous_adapter),
        else: Application.delete_env(:ritmica, :notification_adapter)
    end)

    operator = operator()
    north = published_studio(operator, "scope-delivery-north", "North pilates")
    south = published_studio(operator, "scope-delivery-south", "South yoga")

    for {studio, phone} <- [{north, "+79995551234"}, {south, "+79995551235"}] do
      assert {:ok, _} =
               Notifications.configure(studio.owner.id, studio.org.id, :confirmed, :sms, true)

      request = %{
        branch_id: studio.branch.id,
        service_id: studio.service.id,
        performer_id: studio.performer.id,
        starts_at: SchedulingFixtures.moment(studio, ~T[10:00:00])
      }

      assert {:ok, [_]} =
               Bookings.public_book(studio.org.slug, "notify", %{name: "Guest", phone: phone}, [
                 request
               ])
    end

    worker = inspect(Worker)
    jobs = Repo.all(from(j in Oban.Job, where: j.worker == ^worker, order_by: j.id))
    north_id = north.org.id
    south_id = south.org.id

    assert [
             %{args: %{"organization_id" => ^north_id, "delivery_id" => delivery_id}},
             %{args: %{"organization_id" => ^south_id, "delivery_id" => delivery_id}}
           ] = jobs

    for job <- jobs do
      assert :ok = Worker.perform(job)
      assert :ok = Worker.perform(job)

      prefix = OrganizationStorage.studio_prefix(job.args["organization_id"])
      assert Repo.get!(Delivery, delivery_id, prefix: prefix).status == :delivered
    end

    assert_received {:studio_delivery, %{organization_id: ^north_id, phone: "+79995551234"}}
    assert_received {:studio_delivery, %{organization_id: ^south_id, phone: "+79995551235"}}
    refute_received {:studio_delivery, _}
  end

  defp published_studio(operator, slug, name) do
    owner = account("Owner")

    assert {:ok, org} =
             Organizations.create(operator.id, slug, %{name: name, slug: slug}, %{
               name: "Central",
               time_zone: "Europe/Moscow"
             })

    grant(operator, org, owner, :owner)

    assert {:ok, [branch]} = Organizations.list_branches(owner.id, org.id)
    assert {:ok, _} = Organizations.set_blocks(operator.id, org.id, [:online_booking])

    address =
      SiteAddresses.permanent(org.id)
      |> Ecto.Changeset.change(dns: :verified, https: :verified, verified_at: DateTime.utc_now())
      |> Repo.update!()

    assert {:ok, service} =
             Catalog.create_service(owner.id, org.id, %{name: name, duration_minutes: 30})

    day = Date.add(Date.utc_today(), 7)
    studio = %{org: org, owner: owner, branch: branch, service: service, day: day}
    performer = SchedulingFixtures.performer(studio)
    SchedulingFixtures.shift(studio, performer)
    assert {:ok, _} = Scheduling.availability(owner.id, org.id, branch.id, service.id, day)

    assert {:ok, draft} = Publication.save_draft(owner.id, org.id, %{"branch_ids" => [branch.id]})
    assert {:ok, _} = Publication.mark_ready(owner.id, org.id, draft.revision)
    assert {:ok, _} = Publication.publish(owner.id, org.id, draft.revision, "initial-release")

    Map.merge(studio, %{
      host: address.host,
      path: SiteAddresses.branch_path(org.id, branch.id),
      performer: performer
    })
  end

  defp public_request(conn, studio) do
    conn |> Map.put(:host, studio.host) |> RitmicaWeb.Endpoint.call([])
  end

  test "database rejects a foreign membership and the same connection can query another studio after an error" do
    operator = operator()
    first = business(operator, "storage-east")
    second = business(operator, "storage-west")
    assert {:ok, _} = provision(first, "East")
    assert {:ok, _} = provision(second, "West")

    foreign =
      Repo.get_by!(Membership, organization_id: second.org.id, account_id: second.owner.id)

    prefix = OrganizationStorage.studio_prefix(first.org.id)
    connection = backend_pid()

    assert {:error, %{postgres: %{code: :foreign_key_violation}}} =
             Repo.transaction(
               fn ->
                 {:error, error} =
                   Repo.query(
                     "INSERT INTO #{prefix}.membership_branches (organization_id, membership_id, branch_id) VALUES ($1, $2, 1)",
                     [first.org.id, foreign.id],
                     mode: :savepoint
                   )

                 Repo.rollback(error)
               end,
               mode: :savepoint
             )

    assert backend_pid() == connection
    assert {:ok, [%{name: "West"}]} = Organizations.list_branches(second.owner.id, second.org.id)
    assert {:ok, [%{name: "East"}]} = Organizations.list_branches(first.owner.id, first.org.id)

    set_route(first.org.id, state: "paused")

    assert {:error, :organization_paused} =
             Organizations.list_branches(first.owner.id, first.org.id)
  end

  test "branch undo, calendar tokens and journal reads stay with their studio when IDs match" do
    operator = operator()
    owner = account("Owner of both")
    first = business(operator, "storage-journal-one", owner)
    second = business(operator, "storage-journal-two", owner)
    employee = account("Limited employee")
    assert {:ok, first_branch} = provision(first, "North")
    assert {:ok, second_branch} = provision(second, "South")
    assert first_branch.id == second_branch.id

    grant(owner, first.org, employee, :admin, [first_branch])

    day = ~D[2026-12-09]
    assert {:ok, []} = Journal.list(employee.id, first.org.id, first_branch.id, day, :day)

    assert {:error, :forbidden} =
             Journal.list(employee.id, second.org.id, second_branch.id, day, :day)

    assert {:ok, %{token: undo}} =
             Undo.run(owner.id, first.org.id, :branch, first_branch.id, fn ->
               Organizations.update_branch(owner.id, first.org.id, first_branch.id, %{
                 name: "East"
               })
             end)

    assert {:error, :undo_unavailable} = Undo.apply(owner.id, second.org.id, undo)
    assert {:ok, :undone} = Undo.apply(owner.id, first.org.id, undo)
    assert {:error, :undo_unavailable} = Undo.apply(owner.id, first.org.id, undo)

    assert {:ok, %{name: "North"}} =
             Organizations.get_branch(owner.id, first.org.id, first_branch.id)

    assert {:ok, %{name: "South"}} =
             Organizations.get_branch(owner.id, second.org.id, second_branch.id)

    assert {:ok, audits} = Audit.list_for_organization(owner.id, first.org.id)
    assert Enum.count(audits, &(&1.action == "branch.undo")) == 1

    assert {:ok, first_url} = CalendarFeed.issue(owner.id, first.org.id)
    assert {:ok, second_url} = CalendarFeed.issue(owner.id, second.org.id)
    assert {:ok, _} = CalendarFeed.render(calendar_token(first_url))
    assert {:ok, _} = CalendarFeed.render(calendar_token(second_url))
    assert {:ok, _} = CalendarFeed.revoke(owner.id, first.org.id)
    assert {:error, :not_found} = CalendarFeed.render(calendar_token(first_url))
    assert {:ok, _} = CalendarFeed.render(calendar_token(second_url))
  end

  test "a branch time zone change invalidates and rebuilds the matching studio projection" do
    operator = operator()
    first = business(operator, "storage-projection-one")
    second = business(operator, "storage-projection-two")
    assert {:ok, first_branch} = provision(first, "North")
    assert {:ok, second_branch} = provision(second, "South")

    first_row = projection(first_branch, first.owner.id)
    second_row = projection(second_branch, second.owner.id)
    assert first_row.id == second_row.id
    prefix = Ecto.get_meta(first_branch, :prefix)

    assert {:ok, _} =
             Organizations.update_branch(first.owner.id, first.org.id, first_branch.id, %{
               time_zone: "Europe/London"
             })

    assert Repo.reload!(first_row).revision == 2
    assert Repo.reload!(second_row).revision == 1

    assert :ok =
             Projection.perform(%Oban.Job{
               args: %{
                 "version" => 1,
                 "organization_id" => first.org.id,
                 "id" => first_row.id,
                 "revision" => 2
               }
             })

    assert Repo.get!(Projection, first_row.id, prefix: prefix).projected_revision == 2
    assert Repo.reload!(second_row).projected_revision == 1
  end

  test "client commands and exports use the selected studio despite matching object IDs" do
    operator = operator()
    owner = account("Owner of both")
    first = business(operator, "storage-export-one", owner)
    second = business(operator, "storage-export-two", owner)
    assert {:ok, first_branch} = provision(first, "North")
    assert {:ok, second_branch} = provision(second, "South")

    north = %{name: "North Client", phone: "+79991110001"}
    south = %{name: "South Client", phone: "+79991110002"}

    assert {:ok, client} =
             Customers.create(owner.id, first.org.id, first_branch.id, north, "create")

    assert {:ok, %{id: id}} =
             Customers.create(owner.id, second.org.id, second_branch.id, south, "create")

    assert client.id == id

    assert {:ok, %{id: ^id, name: "North Client"}} =
             Customers.create(owner.id, first.org.id, first_branch.id, north, "create")

    assert {:ok, file_id} =
             DataExchange.prepare_export(owner.id, first.org.id, first_branch.id, :customers)

    assert {:ok, ^file_id} =
             DataExchange.prepare_export(owner.id, second.org.id, second_branch.id, :customers)

    assert {:ok, %{bytes: first_bytes}} = DataExchange.download(owner.id, first.org.id, file_id)
    assert {:ok, %{bytes: second_bytes}} = DataExchange.download(owner.id, second.org.id, file_id)

    assert {:ok, [{2, {:ok, ["North Client", "+79991110001"]}}]} =
             DataExchange.Spreadsheet.read_rows(:customers, first_bytes)

    assert {:ok, [{2, {:ok, ["South Client", "+79991110002"]}}]} =
             DataExchange.Spreadsheet.read_rows(:customers, second_bytes)
  end

  test "each studio can activate its own shop, and provider identities stay unique across schemas" do
    adapters = Application.get_env(:ritmica, :payment_adapters, %{})
    Application.put_env(:ritmica, :payment_adapters, Map.put(adapters, "isolated", __MODULE__))
    on_exit(fn -> Application.put_env(:ritmica, :payment_adapters, adapters) end)

    operator = operator()
    first = business(operator, "storage-payments-one")
    second = business(operator, "storage-payments-two")
    assert {:ok, _} = provision(first, "North")
    assert {:ok, _} = provision(second, "South")

    for studio <- [first, second] do
      assert {:ok, _} = Organizations.set_blocks(operator.id, studio.org.id, [:payments])
    end

    shop = %{
      provider: "isolated",
      account_ref: "241",
      mode: :test,
      secret_ref: "RITMICA_PAYMENT_SECRET_TEST"
    }

    assert {:ok, north} = Payments.register_store(operator.id, first.org.id, shop)
    assert {:error, %Ecto.Changeset{}} = Payments.register_store(operator.id, second.org.id, shop)

    assert {:ok, south} =
             Payments.register_store(operator.id, second.org.id, %{shop | account_ref: "242"})

    assert {:ok, _} = Payments.change_store_active(first.owner.id, first.org.id, north.id, true)
    assert {:ok, _} = Payments.change_store_active(second.owner.id, second.org.id, south.id, true)

    assert {:ok, [%{account_ref: "241", active: true}]} =
             Payments.stores(first.owner.id, first.org.id, :settings)

    assert {:ok, [%{account_ref: "242", active: true}]} =
             Payments.stores(second.owner.id, second.org.id, :settings)
  end

  defp calendar_token(url) do
    url |> URI.parse() |> Map.fetch!(:path) |> Path.basename(".ics")
  end

  defp projection(branch, actor) do
    prefix = Ecto.get_meta(branch, :prefix)

    assert {:ok, performer} =
             Catalog.create_performer(actor, branch.organization_id, %{name: "Coach"})

    assert {:ok, _} =
             Catalog.assign_performer(actor, branch.organization_id, branch.id, performer.id)

    Repo.insert!(
      %Projection{
        organization_id: branch.organization_id,
        branch_id: branch.id,
        performer_id: performer.id,
        day: ~D[2026-12-09],
        projected_revision: 1,
        intervals: []
      },
      prefix: prefix
    )
  end

  test "runtime database role receives data privileges without owning the studio schema" do
    studio = business(operator(), "storage-role")
    Repo.query!("CREATE ROLE ritmica_storage_test_app NOLOGIN")

    assert {:ok, 1} =
             OrganizationSchema.create(studio.org.id,
               application_role: "ritmica_storage_test_app"
             )

    prefix = OrganizationStorage.studio_prefix(studio.org.id)

    assert %{rows: [[true, false, true, false]]} =
             Repo.query!(
               """
               SELECT has_schema_privilege($1, $2, 'USAGE'),
                      has_schema_privilege($1, $2, 'CREATE'),
                      has_table_privilege($1, $2 || '.branches', 'INSERT'),
                      has_table_privilege($1, $2 || '.schema_migrations', 'UPDATE')
               """,
               ["ritmica_storage_test_app", prefix]
             )
  end

  defp provision(studio, name) do
    assert {:ok, 1} = OrganizationSchema.create(studio.org.id)
    set_route(studio.org.id, source: "studio")

    OrganizationStorage.for_organization(studio.org.id, fn context ->
      Ecto.Multi.new()
      |> Ecto.Multi.insert(
        :branch,
        %Branch{organization_id: studio.org.id, name: name, time_zone: "Europe/Moscow"},
        prefix: OrganizationStorage.prefix(context)
      )
      |> Repo.transact()
      |> then(fn {:ok, %{branch: branch}} -> {:ok, branch} end)
    end)
  end

  defp set_route(organization_id, changes) do
    Repo.update_all(
      from(r in "organization_routes",
        prefix: "platform",
        where: r.organization_id == ^organization_id
      ),
      set: changes
    )
  end

  defp backend_pid do
    %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
    pid
  end
end
