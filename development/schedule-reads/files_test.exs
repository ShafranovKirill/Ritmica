Code.require_file("files.exs", __DIR__)

defmodule Ritmica.FileCheckTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{FileCheck, Media, Publication, TestMediaStorage}

  test "S3 distinguishes bucket failure from an object 404 without provisioning" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, {_, port}} = :inet.sockname(listener)

    server =
      Task.async(fn ->
        for status <- ["404 Not Found", "200 OK", "404 Not Found"] do
          {:ok, socket} = :gen_tcp.accept(listener, 3000)
          {:ok, "HEAD " <> _} = :gen_tcp.recv(socket, 0, 3000)

          :ok =
            :gen_tcp.send(
              socket,
              "HTTP/1.1 #{status}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
            )

          :gen_tcp.close(socket)
        end
      end)

    original = Application.get_env(:ritmica, :media_s3)

    Application.put_env(:ritmica, :media_s3, %{
      bucket: "probe",
      region: "us-east-1",
      endpoint: "http://127.0.0.1:#{port}",
      access_key_id: "test",
      secret_access_key: "test",
      security_token: nil,
      virtual_host: false
    })

    try do
      assert {:error, :storage_unavailable} = Media.S3.check_bucket(2000)
      assert :ok = Media.S3.check_bucket(2000)
      assert {:error, :not_found} = Media.S3.head("absent", 2000)
      Task.await(server)
    after
      :gen_tcp.close(listener)

      if original,
        do: Application.put_env(:ritmica, :media_s3, original),
        else: Application.delete_env(:ritmica, :media_s3)
    end
  end

  test "bounded heads outside the route, no content, expiry and unknown outcomes" do
    s = provisioned_business("file-probe")
    org = s.org.id
    actor = s.owner.id
    original = Application.get_env(:ritmica, :media_storage)
    start_supervised!(TestMediaStorage)
    Application.put_env(:ritmica, :media_storage, TestMediaStorage)

    on_exit(fn ->
      if original,
        do: Application.put_env(:ritmica, :media_storage, original),
        else: Application.delete_env(:ritmica, :media_storage)
    end)

    {bytes, 0} = System.cmd("convert", ["-size", "240x240", "gradient:red-blue", "png:-"])

    attrs = %{
      size: byte_size(bytes),
      mime_type: "image/png",
      crop: %{"x" => 0, "y" => 0, "width" => 1, "height" => 1, "rotation" => 0}
    }

    {:ok, u} = Media.start_upload(actor, org, nil, attrs)
    :ok = TestMediaStorage.put_uploaded(u.url, bytes, "image/png")
    {:ok, _} = Media.confirm_upload(actor, org, nil, u.id)
    {:ok, p} = Ritmica.Catalog.create_performer(actor, org, %{name: "Trainer"})
    {:ok, _} = Media.attach_upload(actor, org, p.id, u.id)
    :ok = Media.Worker.perform(%Oban.Job{args: %{"org" => org, "id" => u.id}})
    {:ok, v} = Media.start_upload(actor, org, nil, attrs)

    Repo.get!(Media.Asset, v.id)
    |> Ecto.Changeset.change(updated_at: DateTime.add(DateTime.utc_now(), -2, :day))
    |> Repo.update!()

    before = Agent.get(TestMediaStorage, & &1)
    assert %{complete: true, stats: stats} = result = FileCheck.page(org, :staff)
    assert stats[{:original, :present}].bytes == byte_size(bytes)
    assert stats[{:admin, :present}].bytes > 0
    assert stats[{:client, :present}].bytes > 0
    assert stats[{:upload, :expired}].oldest_seconds >= 172_800
    assert stats[{:staging, :missing}].count == 1
    refute inspect(result) =~ "companies/"

    for error <- [:storage_unavailable, :storage_timeout, :storage_invalid_response] do
      TestMediaStorage.intercept_bounded_requests(fn
        :head, _, _ -> {:error, error}
        :check_bucket, _, check -> check.()
      end)

      assert %{complete: false, stats: unknown} = FileCheck.page(org, :staff)
      assert unknown[{:original, :unknown}].count == 1
    end

    TestMediaStorage.intercept_bounded_requests(fn :check_bucket, _, _ ->
      {:error, :not_found}
    end)

    assert %{complete: false, stats: unavailable} = FileCheck.page(org, :staff)
    assert unavailable[{:staging, :unknown}].count == 2
    assert {:error, :storage_timeout} = Media.Storage.head("unused", Media.Storage.deadline(0))
    assert before == Agent.get(TestMediaStorage, & &1)
    for _ <- 1..19, do: assert({:ok, _} = Media.start_upload(actor, org, nil, attrs))
    assert %{checked: 20, next: cursor, complete: false} = FileCheck.page(org, :staff)
    assert %{checked: 1, next: nil} = FileCheck.page(org, :staff, cursor)
    assert %{complete: false} = FileCheck.page(999_999_999, :forms)
    prefix = Ritmica.OrganizationStorage.studio_prefix(org)
    Repo.query!("ALTER SCHEMA #{prefix} RENAME TO unavailable")
    assert %{complete: false, error: :check_unavailable} = FileCheck.page(org, :staff)
    Repo.query!("ALTER SCHEMA unavailable RENAME TO #{prefix}")
  end

  test "history and current links only match the same form and kind" do
    s = studio("link-probe")
    public!(s)
    org = s.org.id
    actor = s.owner.id

    {:ok, page} =
      Publication.create_form(actor, org, %{
        "name" => "Photos",
        "slug" => "photos",
        "type" => "classic",
        "branch_ids" => [s.branch.id]
      })

    {png, 0} = System.cmd("convert", ["-size", "800x450", "gradient:red-blue", "png:-"])
    publish_site(s.operator, s.owner, s.org)

    for i <- 1..2 do
      {:ok, id} = Publication.Media.upload(actor, org, page.id, "background", png)
      theme = %{"theme" => %{"media" => %{"background" => Publication.Appearance.frames(id)}}}
      {:ok, _} = Publication.save_draft(actor, org, page.id, theme, i)
      {:ok, _} = Publication.mark_ready(actor, org, page.id, i + 1, nil)
      {:ok, _} = Publication.publish(s.operator.id, org, page.id, i + 1, "release-#{i}")
    end

    assert %{complete: true, stats: stats} = FileCheck.page(org, :versions)
    assert stats[{:published, :present}].count == 1
    assert stats[{:history, :present}].count == 1
    assert %{complete: true, stats: sizes} = FileCheck.page(org, :forms)
    assert sizes[{{"background", :original}, :present}].bytes == 2 * byte_size(png)
    assert sizes[{{"background", :band}, :present}].count == 2
    version = Repo.get!(Publication.Version, Repo.get!(Publication.Page, page.id).version_id)

    content =
      put_in(version.content, ["theme", "media", "background", "id"], Ecto.UUID.generate())

    Repo.update!(Ecto.Changeset.change(version, content: content))
    assert FileCheck.page(org, :versions).stats[{:published, :missing}].count == 1
  end
end

defmodule Ritmica.ExportCheckTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{DataExchange, Identity, Organizations, FileCheck}
  alias Ritmica.Reports.Exports

  test "old jobs, immutable files, retained exchange and removal of the original branch" do
    s = studio("files-access")
    org = s.org.id
    other = add_branch(s)
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:reports_and_payroll])
    admin = account("Exporter")
    m = grant(s.owner, s.org, admin, :admin, [s.branch], view_contacts: true)
    actor = admin.id
    {:ok, id} = Exports.queue(actor, org, 3, s.day, s.day)
    job = %Oban.Job{args: %{"organization_id" => org, "id" => id, "action" => "generate"}}
    assert {:cancel, :unsupported_job} = Exports.Worker.perform(%Oban.Job{args: %{"id" => id}})
    assert :pending == Repo.get!(Exports, id).status
    {us, :ok} = :timer.tc(fn -> Exports.Worker.perform(job) end)
    {:ok, %{bytes: bytes}} = Exports.download(actor, org, id)
    IO.inspect({:report, us, byte_size(bytes)})
    assert :ok = Exports.Worker.perform(job)
    assert {:ok, %{bytes: ^bytes}} = Exports.download(actor, org, id)
    assert {:snooze, _} = Exports.process(org, id, "expire")
    assert FileCheck.page(org, :reports).stats[{:ready, :stored}].bytes == byte_size(bytes)
    {:ok, pending} = Exports.queue(actor, org, 3, s.day, s.day)

    {us, {:ok, file}} =
      :timer.tc(fn -> DataExchange.prepare_export(actor, org, s.branch.id, :customers) end)

    record = Repo.get!(DataExchange.Record, file)
    IO.inspect({:exchange, us, byte_size(record.content)})

    Repo.update!(
      Ecto.Changeset.change(record, inserted_at: DateTime.add(DateTime.utc_now(), -30, :day))
    )

    assert {:cancel, :unsupported_job} =
             DataExchange.Worker.perform(%Oban.Job{args: %{"file_id" => file}})

    assert :ok =
             DataExchange.Worker.perform(%Oban.Job{
               args: %{"file_id" => file, "version" => 1, "organization_id" => org}
             })

    assert {:ok, %{bytes: body}} = DataExchange.download(actor, org, file)
    assert body == record.content
    assert FileCheck.page(org, :exchange).stats[{:customers, :stored}].oldest_seconds >= 2_592_000

    assert {:ok, _} =
             Identity.update_member_access(s.owner.id, org, m.id, [other.id], %{
               "view_contacts" => true
             })

    assert {:error, :not_found} = Exports.download(actor, org, id)
    assert {:error, :not_found} = DataExchange.download(actor, org, file)
    assert :ok = Exports.process(org, pending, "generate")
    assert %{status: :failed, content: nil} = Repo.get!(Exports, pending)
  end

  test "isolate XLSX cost inside one checked out transaction" do
    for kind <- [:customers, :bookings], n <- [1, 1000] do
      rows =
        for i <- 1..n do
          case kind do
            :customers ->
              ["Client #{i}", "+7999#{1_000_000 + i}"]

            :bookings ->
              [
                "#{i}",
                "1",
                "2",
                "2026-12-01T10:00:00Z",
                "",
                "#{i}",
                "confirmed",
                "2026-12-01T10:00:00Z",
                "10000",
                "RUB",
                "Room"
              ]
          end
        end

      {:ok, _} = DataExchange.workbook(kind, rows, :export)

      samples =
        for _ <- 1..7 do
          {:ok, sample} =
            Repo.transact(fn ->
              pid = Repo.query!("SELECT pg_backend_pid()").rows
              {us, {:ok, bytes}} = :timer.tc(fn -> DataExchange.workbook(kind, rows, :export) end)
              assert pid == Repo.query!("SELECT pg_backend_pid()").rows
              {:ok, {us, byte_size(bytes)}}
            end)

          sample
        end

      IO.inspect({kind, n, Enum.at(Enum.sort(samples), 3), Enum.max(samples)})
    end
  end
end
