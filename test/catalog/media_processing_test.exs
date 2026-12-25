defmodule Ritmica.MediaProcessingTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo

  import Ecto.Query

  alias Ritmica.{Audit, Catalog, Media, TestMediaStorage}
  alias Ritmica.Media.{Asset, Backfill, Presets, Processor, Prune, Worker}

  @crop %{"x" => 0.5, "y" => 0, "width" => 0.5, "height" => 1, "rotation" => 0}

  setup do
    original = Application.get_env(:ritmica, :media_storage)
    start_supervised!(TestMediaStorage)
    Application.put_env(:ritmica, :media_storage, TestMediaStorage)

    on_exit(fn ->
      if original,
        do: Application.put_env(:ritmica, :media_storage, original),
        else: Application.delete_env(:ritmica, :media_storage)
    end)
  end

  test "portrait cover, square previews and retry preserve the original" do
    bytes = image(400, 800)
    assert {:ok, %{large: cover}, frame} = Media.ImageVariants.framed(:cover, bytes, nil)
    assert dimensions(cover) == "400 237"
    assert {:error, :invalid_crop} = Media.ImageVariants.framed(:cover, bytes, @crop)
    assert {:ok, %{large: ^cover}, ^frame} = Media.ImageVariants.framed(:cover, bytes, frame)
    s = Ritmica.SchedulingFixtures.studio()
    data = "data:image/png;base64," <> Base.encode64(image())
    save = &Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{gallery: &1})
    assert {:ok, %{gallery: [first]}} = save.([%{"data" => data, "crop" => @crop}])
    refute first["original"]
    assert {:error, _} = save.([%{"id" => first["id"], "crop" => %{"x" => 2}}])

    assert {:ok, %{gallery: [second], gallery_sources: sources}} =
             save.([%{"id" => first["id"], "crop" => %{@crop | "x" => 0}}])

    assert sources[first["id"]] == data

    assert {:ok, ^data} =
             Catalog.gallery_original(s.owner.id, s.org.id, :network, s.service.id, first["id"])

    assert {:error, _} =
             Catalog.gallery_original(
               Ritmica.TestFixtures.account().id,
               s.org.id,
               :network,
               s.service.id,
               first["id"]
             )

    refute first["data"] == second["data"]
  end

  test "presets produce budgeted square WebP with the chosen crop and no upscaling" do
    {:ok, preset} = Presets.fetch(:employee_photo)
    bytes = image(240, 120)

    assert {:ok, %{variants: %{admin: admin, client: client}}} =
             Processor.process(bytes, "image/png", @crop, preset)

    for variant <- [admin, client] do
      assert <<"RIFF", _::32, "WEBP", _::binary>> = variant
      assert dimensions(variant) == "120 120"
      assert blue?(variant)
    end

    large = image(2600, 1300)

    assert {:ok, %{variants: %{admin: admin, client: client}}} =
             Processor.process(large, "image/png", @crop, preset)

    assert dimensions(client) == "1200 1200"
    assert dimensions(admin) == "160 160"
    assert byte_size(client) <= 1_000_000
    assert byte_size(admin) <= 30_000

    rotated = %{"x" => 0, "y" => 0.5, "width" => 1, "height" => 0.5, "rotation" => 90}

    assert {:ok, %{variants: %{admin: admin}}} =
             Processor.process(bytes, "image/png", rotated, preset)

    assert blue?(admin)

    assert {:error, :invalid_crop} =
             Processor.process(bytes, "image/png", Map.put(@crop, "width", 0.1), preset)

    assert {:error, :invalid_image} = Processor.process(bytes, "image/jpeg", @crop, preset)
  end

  test "gallery renditions keep the selected square at 320, 720 and 1920" do
    bytes = image(4000, 2000)

    assert {:ok, %{small: small, medium: medium, large: large}, frame} =
             Media.ImageVariants.framed(:square, bytes, @crop)

    assert dimensions(small) == "320 320"
    assert dimensions(medium) == "720 720"
    assert dimensions(large) == "1920 1920"
    assert blue?(small)
    assert blue?(medium)
    assert blue?(large)

    assert {:ok, legacy_large} = Media.ImageVariants.gallery_photo(bytes, frame, 1920)
    assert dimensions(legacy_large) == "1920 1920"
    assert blue?(legacy_large)

    assert {:ok, narrow} = Media.ImageVariants.gallery_photo(image(240, 120), nil, 1920)
    assert dimensions(narrow) == "240 120"
  end

  test "JPEG EXIF orientation, alpha and static WebP inputs are preserved correctly" do
    {:ok, preset} = Presets.fetch(:employee_photo)

    {jpeg, 0} =
      System.cmd("convert", [
        "-size",
        "240x120",
        "xc:red",
        "-fill",
        "blue",
        "-draw",
        "rectangle 120,0 239,119",
        "JPEG:-"
      ])

    # EXIF orientation 6 turns the horizontal source clockwise into a portrait.
    jpeg = with_orientation(jpeg, 6)
    crop = %{"x" => 0, "y" => 0.5, "width" => 1, "height" => 0.5, "rotation" => 0}

    assert {:ok, %{variants: %{admin: admin}}} =
             Processor.process(jpeg, "image/jpeg", crop, preset)

    assert blue?(admin)
    assert dimensions(admin) == "120 120"
    derived = Image.from_binary!(admin)
    assert {:error, _} = Vix.Vips.Image.header_value(derived, "exif-data")

    {png, 0} =
      System.cmd("convert", [
        "-size",
        "120x120",
        "xc:none",
        "-fill",
        "blue",
        "-draw",
        "rectangle 60,0 119,119",
        "PNG:-"
      ])

    full = %{"x" => 0, "y" => 0, "width" => 1, "height" => 1}

    assert {:ok, %{variants: %{admin: alpha_webp}}} =
             Processor.process(png, "image/png", full, preset)

    assert_alpha(alpha_webp)

    # The compressed WebP output is also a valid original for a subsequent upload.
    assert {:ok, %{variants: %{admin: again}}} =
             Processor.process(alpha_webp, "image/webp", full, preset)

    assert_alpha(again)
  end

  test "all EXIF orientations and stored manual rotations crop a large JPEG in the correct direction" do
    {:ok, preset} = Presets.fetch(:employee_photo)

    {jpeg, 0} =
      System.cmd("convert", [
        "-size",
        "4000x3000",
        "xc:red",
        "-fill",
        "lime",
        "-draw",
        "rectangle 2000,0 3999,1499",
        "-fill",
        "blue",
        "-draw",
        "rectangle 0,1500 1999,2999",
        "-fill",
        "yellow",
        "-draw",
        "rectangle 2000,1500 3999,2999",
        "JPEG:-"
      ])

    colors = [
      {1, [255, 0, 0]},
      {2, [0, 255, 0]},
      {3, [255, 255, 0]},
      {4, [0, 0, 255]},
      {5, [255, 0, 0]},
      {6, [0, 0, 255]},
      {7, [255, 255, 0]},
      {8, [0, 255, 0]}
    ]

    for {orientation, rgb} <- colors do
      {w, h} = if orientation >= 5, do: {3000, 4000}, else: {4000, 3000}
      crop = %{"x" => 0.1, "y" => 0.1, "width" => 2300 / w, "height" => 2300 / h}

      assert {:ok, %{variants: %{client: client, admin: admin}}} =
               Processor.process(with_orientation(jpeg, orientation), "image/jpeg", crop, preset)

      assert {1200, 1200, _} = client |> Image.from_binary!() |> Image.shape()
      assert_pixel(admin, rgb)
    end

    for {angle, w, h, rgb} <- [
          {90, 3000, 4000, [0, 0, 255]},
          {180, 4000, 3000, [255, 255, 0]},
          {270, 3000, 4000, [0, 255, 0]}
        ] do
      crop = %{
        "x" => 0.1,
        "y" => 0.1,
        "width" => 2300 / w,
        "height" => 2300 / h,
        "rotation" => angle
      }

      assert {:ok, %{variants: %{admin: admin}}} =
               Processor.process(jpeg, "image/jpeg", crop, preset)

      assert_pixel(admin, rgb)
    end
  end

  test "declared dimensions, truncated input and animation are rejected" do
    {:ok, preset} = Presets.fetch(:employee_photo)
    full = %{"x" => 0, "y" => 0, "width" => 1, "height" => 1}

    oversized_jpeg =
      <<0xFF, 0xD8, 0xFF, 0xC0, 11::16, 8, 12_000::16, 12_000::16, 1, 1, 0x11, 0>>

    assert {:error, :too_many_pixels} =
             Processor.process(oversized_jpeg, "image/jpeg", full, preset)

    truncated_jpeg = <<0xFF, 0xD8, 0xFF, 0xC0, 11::16, 8, 120::16, 120::16, 1, 1, 0x11, 0>>

    assert {:error, :invalid_image} =
             Processor.process(truncated_jpeg, "image/jpeg", full, preset)

    png =
      <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", 50_000::32, 50_000::32, 8, 2, 0, 0, 0, 0::32,
        0::32, "IEND", 0::32>>

    assert {:error, :too_many_pixels} = Processor.process(png, "image/png", full, preset)

    apng =
      <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", 120::32, 120::32, 8, 2, 0, 0, 0, 0::32, 8::32,
        "acTL", 2::32, 0::32, 0::32, 0::32, "IEND", 0::32>>

    assert {:error, :animated} = Processor.process(apng, "image/png", full, preset)

    webp =
      <<"RIFF", 22::little-32, "WEBP", "VP8X", 10::little-32, 2, 0::24, 119::little-24,
        119::little-24>>

    assert {:error, :animated} = Processor.process(webp, "image/webp", full, preset)
  end

  test "a staged upload seals immutable original, atomically attaches and publishes in a studio schema" do
    s = provisioned_business("photo-studio")
    actor = s.owner.id
    org = s.org.id
    bytes = image()
    other = account("Other")

    assert {:error, :forbidden} = Media.start_upload(other.id, org, nil, attrs(bytes))

    assert {:error, :too_large} =
             Media.start_upload(actor, org, nil, %{attrs(bytes) | size: 10_000_001})

    assert {:ok, upload} = Media.start_upload(actor, org, nil, attrs(bytes))
    assert :ok = TestMediaStorage.put_uploaded(upload.url, bytes <> "extra", "image/png")
    assert {:error, :upload_changed} = Media.confirm_upload(actor, org, nil, upload.id)
    assert :ok = TestMediaStorage.put_uploaded(upload.url, bytes, "image/png")
    assert {:ok, %{status: :uploaded} = sealed} = Media.confirm_upload(actor, org, nil, upload.id)

    # Repeating the still-valid staging PUT cannot replace the sealed original.
    assert :ok = TestMediaStorage.put_uploaded(upload.url, "replacement", "image/png")
    assert {:ok, ^bytes} = TestMediaStorage.get(sealed.source_key)

    assert {:ok, person} = Catalog.create_performer(actor, org, %{name: "Trainer"})
    revision = person.updated_at
    assert {:ok, %{active: nil, pending: nil}} = Media.status(actor, org, person.id)
    assert {:ok, %{status: :pending}} = Media.attach_upload(actor, org, person.id, upload.id)
    assert_enqueued(worker: Worker, args: %{org: org, id: upload.id})
    assert {:ok, %{active: nil, pending: %{id: id}}} = Media.status(actor, org, person.id)
    assert id == upload.id

    assert :ok = perform_job(Worker, %{org: org, id: upload.id})
    assert :ok = perform_job(Worker, %{org: org, id: upload.id})

    assert {:ok, %{active: %{id: ^id, status: :ready} = ready, pending: nil}} =
             Media.status(actor, org, person.id)

    assert {:ok, %{url: "https://storage.example/read/" <> _, asset_id: ^id, bytes: size}} =
             Media.active_variant(org, person.id, :admin)

    assert size <= 30_000

    assert {:ok, "https://storage.example/read/" <> _} =
             Media.original_url(actor, org, person.id, id)

    assert {:error, :not_found} = Media.active_variant(org + 100_000, person.id, :admin)

    foreign = provisioned_business("other-photo-studio")

    {:ok, peer} =
      Catalog.create_performer(foreign.owner.id, foreign.org.id, %{name: "Other trainer"})

    assert peer.id == person.id

    assert {:ok, %{asset_id: ^id}} =
             Catalog.staff_photo_variant(actor, org, person.id, :admin, id)

    assert {:error, :not_found} =
             Catalog.staff_photo_variant(foreign.owner.id, foreign.org.id, peer.id, :admin, id)

    assert {:error, _} = Catalog.staff_photo_variant(foreign.owner.id, org, person.id, :admin, id)

    assert {:ok, row} = Catalog.performer_profile(actor, org, person.id)
    assert row.updated_at == revision
    assert row.thumbnail_data == "/panel/companies/#{org}/staff/#{person.id}/photos/#{id}/admin"
    assert row.photo_data == "/panel/companies/#{org}/staff/#{person.id}/photos/#{id}/client"
    assert {:ok, ^bytes} = TestMediaStorage.get(ready.source_key)

    # The published photo is a business change to the performer. Media rows
    # track the technical lifecycle, while the audit records only masked fields.
    filters = %{subject_type: "performer", subject: person.id, action: "performer.updated"}
    assert {:ok, %{rows: [audit]}} = Audit.overview(actor, org, filters, nil)
    assert audit.initiator == "system"
    assert audit.changes == %{"photo_data" => %{}, "thumbnail_data" => %{}}

    assert {:ok, %{source_key: key}} =
             Media.recrop(actor, org, person.id, %{@crop | "x" => 0} |> Map.put("asset_id", id))

    assert key == ready.source_key
    assert {:ok, %{active: %{id: ^id}, pending: recrop}} = Media.status(actor, org, person.id)
    assert :ok = perform_job(Worker, %{org: org, id: recrop.id})

    assert {:error, :stale_editor} =
             Media.recrop(actor, org, person.id, Map.put(@crop, "asset_id", id))

    assert {:ok, %{active: %{id: new_id, variants: variants}, pending: nil}} =
             Media.status(actor, org, person.id)

    assert new_id == recrop.id and new_id != id
    assert {:ok, cropped} = TestMediaStorage.get(variants["admin"]["key"])
    refute blue?(cropped)
    assert Repo.get!(Asset, id).status == :retired

    # Cleanup can remove a retired variant but must retain an original used by its recrop.
    Repo.update_all(from(a in Asset, where: a.id == ^id),
      set: [updated_at: DateTime.add(DateTime.utc_now(), -8 * 86_400)]
    )

    assert :ok = perform_job(Prune, %{})
    refute Repo.get(Asset, id)
    assert {:error, :not_found} = TestMediaStorage.get(ready.variants["admin"]["key"])
    assert {:ok, ^bytes} = TestMediaStorage.get(ready.source_key)
  end

  test "confirmation shares a transaction deadline and retires an ambiguous copy" do
    s = provisioned_business("photo-confirm-timeout")
    actor = s.owner.id
    org = s.org.id
    bytes = image()

    assert {:ok, upload} = Media.start_upload(actor, org, nil, attrs(bytes))
    assert :ok = TestMediaStorage.put_uploaded(upload.url, bytes, "image/png")

    TestMediaStorage.intercept_bounded_requests(fn action, timeout, perform ->
      send(self(), {action, timeout})
      Process.sleep(15)
      perform.()
    end)

    assert {:ok, %{status: :uploaded}} = Media.confirm_upload(actor, org, nil, upload.id)
    assert_received {:head, first_budget}
    assert_received {:copy, second_budget}
    assert_received {:head, third_budget}
    assert first_budget in 1..8_000
    assert third_budget < second_budget and second_budget < first_budget

    assert {:error, :storage_timeout} =
             Media.Storage.head("expired", Media.Storage.deadline(0))

    refute_received {:head, _}

    assert {:ok, next} = Media.start_upload(actor, org, nil, attrs(bytes))
    assert :ok = TestMediaStorage.put_uploaded(next.url, bytes, "image/png")

    TestMediaStorage.intercept_bounded_requests(fn
      :copy, _timeout, perform ->
        # The server may finish a COPY even if the request times out.
        :ok = perform.()
        {:error, :storage_unavailable}

      _, _, perform ->
        perform.()
    end)

    assert {:error, :storage_unavailable} = Media.confirm_upload(actor, org, nil, next.id)
    assert %Asset{status: :superseded, source_key: source} = Repo.get!(Asset, next.id)

    assert :ok = TestMediaStorage.put_uploaded(next.url, "replacement", "image/png")
    assert {:error, :invalid_upload} = Media.confirm_upload(actor, org, nil, next.id)
    assert {:ok, ^bytes} = TestMediaStorage.get(source)
  end

  test "a stalled S3 request respects the remaining HTTP budget" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, {_, port}} = :inet.sockname(listener)
    caller = self()

    {:ok, server} =
      Task.start(fn ->
        with {:ok, socket} <- :gen_tcp.accept(listener, 2_000),
             {:ok, _request} <- :gen_tcp.recv(socket, 0, 2_000) do
          send(caller, :storage_request_received)

          receive do
            :stop -> :ok
          after
            2_000 -> :ok
          end

          :gen_tcp.close(socket)
        end
      end)

    original = Application.get_env(:ritmica, :media_s3)
    endpoint = "http://127.0.0.1:#{port}"

    Application.put_env(:ritmica, :media_storage, Media.S3)

    Application.put_env(:ritmica, :media_s3, %{
      bucket: "timeout-test",
      region: "us-east-1",
      endpoint: endpoint,
      browser_endpoint: endpoint,
      access_key_id: "test",
      secret_access_key: "test",
      security_token: nil,
      virtual_host: false
    })

    try do
      started_at = System.monotonic_time(:millisecond)

      assert {:error, reason} = Media.Storage.head("stalled", Media.Storage.deadline(250))
      assert reason in [:storage_timeout, :storage_unavailable]
      assert System.monotonic_time(:millisecond) - started_at < 1_000
      assert_received :storage_request_received
    after
      send(server, :stop)
      :gen_tcp.close(listener)

      if original,
        do: Application.put_env(:ritmica, :media_s3, original),
        else: Application.delete_env(:ritmica, :media_s3)
    end
  end

  test "failed and superseded jobs preserve the previously active photo" do
    s = business(operator(), "photo-race")
    actor = s.owner.id
    org = s.org.id
    {:ok, person} = Catalog.create_performer(actor, org, %{name: "Trainer"})
    first = stage(actor, org, person.id, image())
    assert :ok = perform_job(Worker, %{org: org, id: first.id})

    second = stage(actor, org, person.id, "invalid image")
    assert :ok = perform_job(Worker, %{org: org, id: second.id})

    assert {:ok, %{active: %{id: id}, pending: %{id: failed, status: :failed}}} =
             Media.status(actor, org, person.id)

    assert id == first.id and failed == second.id
    assert {:ok, %{status: :pending}} = Media.retry(actor, org, person.id, failed)

    third = stage(actor, org, person.id, image(220, 110))
    assert :ok = perform_job(Worker, %{org: org, id: second.id})
    assert Repo.get!(Asset, second.id).status == :superseded

    assert {:ok, %{active: %{id: ^id}, pending: %{id: third_id}}} =
             Media.status(actor, org, person.id)

    assert third_id == third.id
    assert :ok = perform_job(Worker, %{org: org, id: third.id})
    assert {:ok, %{active: %{id: ^third_id}, pending: nil}} = Media.status(actor, org, person.id)
  end

  test "legacy photographs backfill losslessly without replacing existing pictures before ready" do
    s = provisioned_business("legacy-photos")
    org = s.org.id
    actor = s.owner.id
    bytes = image()
    legacy = "data:image/png;base64," <> Base.encode64(bytes)
    {:ok, person} = Catalog.create_performer(actor, org, %{name: "Trainer", photo_data: legacy})

    assert :ok = perform_job(Backfill, %{org: org})
    assert :ok = perform_job(Backfill, %{org: org})
    assert {:ok, %{active: nil, pending: pending}} = Media.status(actor, org, person.id)
    assert Repo.aggregate(from(a in Asset, where: a.organization_id == ^org), :count) == 1
    assert {:ok, %{photo_data: ^legacy}} = Catalog.performer_profile(actor, org, person.id)

    assert :ok = perform_job(Worker, %{org: org, id: pending.id})
    assert {:ok, %{active: active, pending: nil}} = Media.status(actor, org, person.id)
    assert {:ok, ^bytes} = TestMediaStorage.get(active.source_key)
    assert active.crop["width"] == 0.5

    assert :ok = perform_job(Backfill, %{org: org})
    assert Repo.aggregate(from(a in Asset, where: a.organization_id == ^org), :count) == 1

    # Legacy API writes supersede an S3 version and retain their old compatibility behavior.
    assert {:ok, _} = Catalog.update_performer(actor, org, person.id, %{photo_data: nil})
    assert {:ok, %{active: nil, pending: nil}} = Media.status(actor, org, person.id)
  end

  test "legacy portrait processing supports a top-aligned square and skips repeated requests" do
    s = provisioned_business("legacy-top-portrait")
    org = s.org.id
    actor = s.owner.id
    bytes = image(480, 600)
    legacy = "data:image/png;base64," <> Base.encode64(bytes)
    crop = %{"x" => 0, "y" => 0, "width" => 1, "height" => 0.8, "rotation" => 0}
    {:ok, person} = Catalog.create_performer(actor, org, %{name: "Trainer", photo_data: legacy})

    assert {:ok, pending} = Media.queue_legacy(org, person.id, crop)
    assert {:ok, :skipped} = Media.queue_legacy(org, person.id, crop)
    assert :ok = perform_job(Worker, %{org: org, id: pending.id})
    assert {:ok, %{active: active, pending: nil}} = Media.status(actor, org, person.id)
    assert active.crop == crop
    assert {:ok, ^bytes} = TestMediaStorage.get(active.source_key)
    assert {:ok, client} = TestMediaStorage.get(active.variants["client"]["key"])
    assert dimensions(client) == "480 480"
    assert {:ok, :skipped} = Media.queue_legacy(org, person.id, crop)
  end

  defp attrs(bytes), do: %{mime_type: "image/png", size: byte_size(bytes), crop: @crop}

  defp stage(actor, org, performer_id, bytes) do
    {:ok, upload} = Media.start_upload(actor, org, performer_id, attrs(bytes))
    :ok = TestMediaStorage.put_uploaded(upload.url, bytes, "image/png")
    {:ok, _} = Media.confirm_upload(actor, org, performer_id, upload.id)
    {:ok, asset} = Media.attach_upload(actor, org, performer_id, upload.id)
    asset
  end

  defp image(width \\ 240, height \\ 120) do
    {bytes, 0} =
      System.cmd("convert", [
        "-size",
        "#{width}x#{height}",
        "xc:red",
        "-fill",
        "blue",
        "-draw",
        "rectangle #{div(width, 2)},0 #{width - 1},#{height - 1}",
        "PNG:-"
      ])

    bytes
  end

  defp dimensions(bytes) do
    image_command(bytes, ["-format", "%w %h", "info:"])
  end

  defp blue?(bytes) do
    pixel = image_command(bytes, ["-format", "%[fx:p{10,10}.b]", "info:"])
    {blue, _} = Float.parse(pixel)
    blue > 0.8
  end

  defp assert_alpha(bytes) do
    image = Image.from_binary!(bytes)
    assert [_, _, _, 0] = Image.get_pixel!(image, 10, 10)
    assert [_, _, blue, 255] = Image.get_pixel!(image, 100, 10)
    assert blue > 200
  end

  defp assert_pixel(bytes, rgb) do
    image = Image.from_binary!(bytes)
    assert {160, 160, 3} = Image.shape(image)
    actual = Image.get_pixel!(image, 10, 10)
    assert Enum.all?(Enum.zip(actual, rgb), fn {got, expected} -> abs(got - expected) < 20 end)
  end

  defp with_orientation(<<0xFF, 0xD8, data::binary>>, orientation) do
    exif =
      <<"Exif", 0, 0, "II", 42::little-16, 8::little-32, 1::little-16, 0x112::little-16,
        3::little-16, 1::little-32, orientation::little-16, 0::16, 0::little-32>>

    <<0xFF, 0xD8, 0xFF, 0xE1, byte_size(exif) + 2::16, exif::binary, data::binary>>
  end

  defp image_command(bytes, args) do
    file = Path.join(System.tmp_dir!(), Ecto.UUID.generate() <> ".webp")
    File.write!(file, bytes)

    try do
      {output, 0} = System.cmd("convert", [file | args])
      output
    after
      File.rm(file)
    end
  end
end
