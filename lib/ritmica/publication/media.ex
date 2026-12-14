defmodule Ritmica.Publication.Media do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{
    Access,
    OrganizationCleanup,
    Organizations,
    OrganizationStorage,
    Publication,
    Repo
  }

  alias Ritmica.Publication.{MediaPrune, Page, PublishedForm, Version}

  @primary_key {:id, :binary_id, autogenerate: true}
  @kinds ~w(background cover logo)
  @variants %{"480" => :small, "960" => :medium, "1600" => :large, "band" => :band}
  @max_bytes 12 * 1024 * 1024
  @logo_max_bytes 4 * 1024 * 1024
  @limits ~w(-limit thread 1 -limit memory 256MiB -limit map 256MiB -limit disk 512MiB -limit width 32KP -limit height 32KP)
  @frame %{"x" => 50, "y" => 50, "zoom" => 100}

  schema "booking_media" do
    field(:form_id, :id)
    field(:kind, :string)
    field(:attached_at, :utc_datetime_usec)
    field(:band, :binary, redact: true)
    field(:original, :binary, redact: true)
    field(:small, :binary, redact: true)
    field(:medium, :binary, redact: true)
    field(:large, :binary, redact: true)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def max_bytes, do: @max_bytes

  def logo_max_bytes, do: @logo_max_bytes

  def frames(id, "logo"), do: %{"id" => id}
  def frames(id, "cover"), do: Map.merge(frames(id), %{"fit" => "contain", "shade" => 0})
  def frames(id, "background"), do: frames(id)

  def frames(id), do: %{"id" => id, "wide" => @frame, "narrow" => @frame, "shade" => 25}

  def settings(theme, kind), do: get_in(theme, ["media", kind])

  def upload(actor, org, form, kind, data) when kind in @kinds do
    with {:ok, _} <- Publication.preview(actor, org, form),
         {:ok, variants} <- process(kind, data) do
      Ritmica.OrganizationStorage.run(org, fn ->
        Ritmica.Audit.with_source(:account, actor, fn ->
          with {:ok, _} <- Publication.preview(actor, org, form),
               {:ok, asset} <-
                 Repo.insert(
                   struct!(
                     __MODULE__,
                     Map.merge(variants, %{form_id: form, kind: kind, original: data})
                   ),
                   log: false
                 ),
               {:ok, _} <-
                 Ritmica.Audit.record(
                   actor,
                   org,
                   "booking_media.uploaded",
                   asset.id,
                   nil,
                   "booking_media"
                 ) do
            {:ok, asset.id}
          end
        end)
      end)
    end
  end

  def validate(form, %{"theme" => theme}) do
    case theme["media"] do
      nil ->
        :ok

      media when is_map(media) ->
        if Enum.all?(media, &valid_setting?(form, &1)), do: :ok, else: {:error, :invalid_media}

      _ ->
        {:error, :invalid_media}
    end
  end

  def validate(_, _), do: {:error, :invalid_media}

  # Called under the organization lock in the same transaction as the draft write.
  def touch_references(nil, _, _), do: :ok

  def touch_references(form, previous, content) do
    ids =
      for snapshot <- [previous, content],
          {_, %{"id" => id}} <- get_in(snapshot, ["theme", "media"]) || %{},
          do: id

    Repo.update_all(from(m in __MODULE__, where: m.form_id == ^form and m.id in ^ids),
      set: [attached_at: DateTime.utc_now()]
    )

    :ok
  end

  defp valid_setting?(form, {"logo", %{"id" => id}}), do: asset_exists?(form, "logo", id)

  defp valid_setting?(
         form,
         {kind, %{"id" => id, "wide" => wide, "narrow" => narrow, "shade" => shade} = setting}
       )
       when kind in ~w(background cover) and is_integer(shade) and shade in 0..80 do
    setting["fit"] in [nil, "contain", "cover"] and valid_frame?(wide) and
      valid_frame?(narrow) and asset_exists?(form, kind, id)
  end

  defp valid_setting?(_, _), do: false

  defp asset_exists?(form, kind, id) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      Repo.exists?(
        from(m in __MODULE__, where: m.id == ^id and m.form_id == ^form and m.kind == ^kind)
      )
    else
      _ -> false
    end
  end

  defp valid_frame?(%{"x" => x, "y" => y, "zoom" => zoom}),
    do:
      is_integer(x) and x in 0..100 and is_integer(y) and y in 0..100 and is_integer(zoom) and
        zoom in 100..300

  defp valid_frame?(_), do: false

  def private_variant(actor, org, form, id, variant) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, field} <- Map.fetch(@variants, variant) do
      Ritmica.OrganizationStorage.run(org, fn ->
        with {:ok, _} <- Publication.preview(actor, org, form),
             do: bytes(form, id, field)
      end)
    else
      _ -> {:error, :not_found}
    end
  end

  def public_variant(org, form, id, variant) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, field} <- Map.fetch(@variants, variant) do
      PublishedForm.with_version({org, {:id, form}, nil}, fn _, page, _ ->
        # A previously published image remains valid across replacements while the form is live.
        if published_reference?(page.id, id) do
          bytes(page.id, id, field)
        else
          {:error, :not_found}
        end
      end)
    else
      _ -> {:error, :not_found}
    end
  end

  defp published_reference?(form, id) do
    Repo.exists?(
      from(v in Version,
        where: v.form_id == ^form,
        where:
          fragment(
            "? #>> '{theme,media,background,id}' = ? OR ? #>> '{theme,media,cover,id}' = ? OR ? #>> '{theme,media,logo,id}' = ?",
            v.content,
            ^id,
            v.content,
            ^id,
            v.content,
            ^id
          )
      )
    )
  end

  defp bytes(form, id, field) do
    Access.found(
      Repo.one(
        from(m in __MODULE__,
          where: m.form_id == ^form and m.id == ^id and field(m, ^field) != ^<<>>,
          select: field(m, ^field)
        )
      )
    )
  end

  def prune do
    now = DateTime.utc_now()
    unattached = DateTime.add(now, -1, :day)
    attached = DateTime.add(now, -30, :day)

    query =
      from(m in __MODULE__,
        join: p in Page,
        on: p.id == m.form_id,
        where:
          (is_nil(m.attached_at) and m.inserted_at < ^unattached) or m.attached_at < ^attached,
        select: {p.organization_id, p.id, m.id}
      )

    legacy =
      if OrganizationStorage.legacy_routes?(),
        do: Enum.group_by(Repo.all(query), &elem(&1, 0)),
        else: %{}

    studios =
      Repo.all(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.source == "studio",
          select: {r.organization_id, :studio}
        )
      )

    OrganizationCleanup.run(
      MediaPrune,
      Enum.concat(legacy, studios),
      fn
        org, :studio ->
          with {:ok, rows} <-
                 OrganizationStorage.run(org, fn ->
                   {:ok, Repo.all(from([_, p] in query, where: p.organization_id == ^org))}
                 end),
               do: prune_candidates(org, rows, unattached, attached)

        org, rows ->
          prune_candidates(org, rows, unattached, attached)
      end
    )
  end

  defp prune_candidates(org, candidates, unattached, attached) do
    Enum.reduce_while(candidates, {:ok, :done}, fn {^org, form, id}, _ ->
      result =
        OrganizationStorage.run(org, fn ->
          with {:ok, _} <- Organizations.lock(org) do
            draft = Repo.one(from(p in Page, where: p.id == ^form, select: p.draft))
            referenced = Enum.any?(@kinds, &(get_in(draft, ["theme", "media", &1, "id"]) == id))

            unless referenced || published_reference?(form, id) do
              Repo.delete_all(
                from(m in __MODULE__,
                  where: m.id == ^id,
                  where:
                    (is_nil(m.attached_at) and m.inserted_at < ^unattached) or
                      m.attached_at < ^attached
                )
              )
            end

            {:ok, :done}
          end
        end)

      case result do
        {:ok, _} -> {:cont, result}
        {:error, _} -> {:halt, result}
      end
    end)
  end

  # Staff portraits use the same bounded decoder and private temporary directory as form media.
  def staff_thumbnail("data:image/" <> image) do
    with [_, encoded] <- String.split(image, ";base64,", parts: 2),
         true <- byte_size(encoded) <= 700_000,
         {:ok, bytes} <- Base.decode64(encoded),
         {:ok, thumbnail} <- process_image("staff", bytes) do
      {:ok, "data:image/webp;base64," <> Base.encode64(thumbnail)}
    else
      _ -> {:error, :invalid_image}
    end
  end

  def staff_thumbnail(_), do: {:error, :invalid_image}

  def catalog_photo(bytes) when is_binary(bytes) and byte_size(bytes) <= 5 * 1024 * 1024 do
    with {:ok, image} <- process_image("catalog", bytes),
         do: {:ok, "data:image/webp;base64," <> Base.encode64(image)}
  end

  def catalog_photo(_), do: {:error, :too_large}

  defp process(kind, data) when is_binary(data) and byte_size(data) <= @max_bytes do
    if kind == "logo" and byte_size(data) > @logo_max_bytes do
      {:error, :too_large}
    else
      process_image(kind, data)
    end
  end

  defp process(_, _), do: {:error, :too_large}

  defp process_image(kind, data) do
    with {:ok, format} <- format(data),
         {:ok, directory} <- temporary_directory() do
      try do
        source = Path.join(directory, "source")
        input = format <> ":" <> source

        with :ok <- File.write(source, data),
             :ok <- inspect_image(input, kind) do
          variants(input, directory, kind)
        end
      after
        File.rm_rf(directory)
      end
    end
  end

  defp variants(input, directory, "catalog"), do: encode(input, directory, 1280, 350 * 1024)

  defp variants(input, directory, "staff") do
    path = Path.join(directory, "portrait.webp")

    with {:ok, _} <-
           magick("convert", [
             input,
             "-auto-orient",
             "-strip",
             "-thumbnail",
             "96x96^",
             "-gravity",
             "center",
             "-extent",
             "96x96",
             "-quality",
             "78",
             "WEBP:" <> path
           ]) do
      File.read(path)
    end
  end

  defp variants(input, directory, "logo") do
    with {:ok, small} <- encode(input, directory, 480, 120 * 1024) do
      {:ok, %{small: small, medium: <<>>, large: <<>>, band: <<>>}}
    end
  end

  defp variants(input, directory, _) do
    with {:ok, small} <- encode(input, directory, 480, 120 * 1024),
         {:ok, medium} <- encode(input, directory, 960, 120 * 1024),
         {:ok, large} <- encode(input, directory, 1600, 350 * 1024),
         {:ok, band} <- encode(input, directory, 960, 100 * 1024) do
      {:ok, %{small: small, medium: medium, large: large, band: band}}
    end
  end

  defp format(<<255, 216, 255, _::binary>>), do: {:ok, "JPEG"}

  defp format(<<137, "PNG", 13, 10, 26, 10, chunks::binary>>),
    do: png_format(chunks)

  defp format(<<"RIFF", _::32, "WEBPVP8X", 10::little-32, flags, _::binary>>)
       when Bitwise.band(flags, 2) != 0, do: {:error, :animated}

  defp format(<<"RIFF", _::32, "WEBP", _::binary>>), do: {:ok, "WEBP"}
  defp format(_), do: {:error, :unsupported_format}

  defp png_format(<<_::32, "acTL", _::binary>>), do: {:error, :animated}
  defp png_format(<<_::32, "IEND", _::binary>>), do: {:ok, "PNG"}

  defp png_format(<<size::32, _::32, _::binary-size(size), _::32, rest::binary>>),
    do: png_format(rest)

  defp png_format(_), do: {:error, :invalid_image}

  defp temporary_directory do
    directory = Path.join(System.tmp_dir!(), "ritmica-media-" <> Ecto.UUID.generate())
    with :ok <- File.mkdir(directory), :ok <- File.chmod(directory, 0o700), do: {:ok, directory}
  end

  defp inspect_image(input, kind) do
    with {:ok, dimensions} <-
           magick("identify", ["-ping", "-format", "%w %h %n orientation:%[orientation]", input]),
         [width, height, "1", orientation] <- String.split(dimensions),
         {w, ""} <- Integer.parse(width),
         {h, ""} <- Integer.parse(height) do
      {w, h} =
        if orientation in ~w(orientation:LeftTop orientation:RightTop orientation:RightBottom orientation:LeftBottom),
          do: {h, w},
          else: {w, h}

      cond do
        w * h > 32_000_000 -> {:error, :too_many_pixels}
        kind == "logo" and (w != h or w < 128) -> {:error, :logo_dimensions}
        kind in ["cover", "background"] and (w < 640 or h < 360) -> {:error, :too_small}
        true -> :ok
      end
    else
      _ -> {:error, :invalid_image}
    end
  end

  defp encode(input, directory, width, budget) do
    file = Path.join(directory, "variant.webp")

    Enum.reduce_while([78, 62, 46, 32, 20], {:error, :encoding_failed}, fn quality, _ ->
      args = [
        input,
        "-auto-orient",
        "-strip",
        "-resize",
        "#{width}x#{width}>",
        "-quality",
        to_string(quality),
        "WEBP:" <> file
      ]

      with {:ok, _} <- magick("convert", args),
           {:ok, %{size: size}} <- File.stat(file),
           true <- size <= budget do
        {:halt, File.read(file)}
      else
        false -> {:cont, {:error, :encoding_failed}}
        _ -> {:halt, {:error, :invalid_image}}
      end
    end)
  end

  defp magick(command, args) do
    case System.cmd(
           "timeout",
           [
             "-k",
             "2s",
             "12s",
             command | @limits ++ ["-regard-warnings", "-limit", "list-length", "2"] ++ args
           ],
           stderr_to_stdout: true
         ) do
      {output, 0} -> {:ok, output}
      _ -> {:error, :invalid_image}
    end
  rescue
    ErlangError -> {:error, :processor_unavailable}
  end
end
