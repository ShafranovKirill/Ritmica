defmodule Ritmica.Publication.Media do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{
    Access,
    Repo
  }

  alias Ritmica.Publication.{EditorScope, PublishedForm, Version}
  alias Ritmica.Media.ImageVariants

  @primary_key {:id, :binary_id, autogenerate: true}
  @kinds ~w(background cover logo)
  def kinds, do: @kinds
  @variants %{"480" => :small, "960" => :medium, "1600" => :large, "band" => :band}

  schema "booking_media" do
    field(:form_id, :id)
    field(:kind, :string)
    field(:attached_at, :utc_datetime_usec)
    field(:band, :binary, redact: true)
    field(:crop, :map, load_in_query: false)
    field(:original, :binary, redact: true)
    field(:small, :binary, redact: true)
    field(:medium, :binary, redact: true)
    field(:large, :binary, redact: true)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  # Required by the historical staff thumbnail migration.
  defdelegate staff_thumbnail(photo), to: ImageVariants
  defdelegate gallery_photo(bytes, crop, size), to: ImageVariants

  def upload(actor, org, form, kind, data) when kind in @kinds do
    with {:ok, _} <- EditorScope.authorize_media(actor, org, form),
         {:ok, variants} <- ImageVariants.process(kind, data) do
      save(actor, org, form, kind, data, variants)
    end
  end

  def cover(actor, org, form, bytes, frame) do
    with {:ok, _} <- EditorScope.authorize_media(actor, org, form),
         {:ok, variants, crop} <- ImageVariants.framed(:cover, bytes, frame),
         do: save(actor, org, form, "cover", bytes, Map.put(variants, :crop, crop))
  end

  def prepare_cover(bytes, frame) do
    with {:ok, variants, crop} <- ImageVariants.framed(:cover, bytes, frame) do
      {:ok,
       Map.merge(variants, %{id: Ecto.UUID.generate(), crop: crop, original: bytes, kind: "cover"})}
    end
  end

  def attach_cover(_, _, nil), do: :ok

  def attach_cover(actor, page, pending) do
    asset =
      struct!(
        __MODULE__,
        Map.merge(pending, %{form_id: page.id, attached_at: DateTime.utc_now()})
      )

    with {:ok, _} <- Repo.insert(asset, log: false),
         {:ok, _} <-
           Ritmica.Audit.record(
             actor,
             page.organization_id,
             "booking_media.uploaded",
             asset.id,
             nil,
             "booking_media"
           ),
         do: :ok
  end

  def preview_asset(actor, org, preview, id, size) do
    with {:ok, {form, _, content, pending}} <-
           preview,
         true <-
           Enum.any?(content["theme"]["media"] || %{}, fn {_, asset} -> asset["id"] == id end) do
      case {pending, size} do
        {%{id: ^id}, "original"} ->
          {:ok, {pending.original, pending.crop}}

        {%{id: ^id}, _} ->
          with {:ok, key} <- Map.fetch(@variants, size), do: Map.fetch(pending, key)

        {_, "original"} ->
          original(actor, org, form, id)

        _ ->
          private_variant(actor, org, form, id, size)
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def original(actor, org, form, id) do
    Ritmica.OrganizationStorage.run(org, fn ->
      with {:ok, _} <- EditorScope.authorize_media(actor, org, form),
           {:ok, uuid} <- Ecto.UUID.cast(id) do
        Access.found(
          Repo.one(
            from(m in __MODULE__,
              where: m.form_id == ^form and m.id == ^uuid and m.kind in ["cover", "background"],
              select: {m.original, m.crop}
            )
          )
        )
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp save(actor, org, form, kind, data, variants) do
    Ritmica.OrganizationStorage.run(org, fn ->
      Ritmica.Audit.with_source(:account, actor, fn ->
        with {:ok, _} <- EditorScope.authorize_media(actor, org, form),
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
    setting["fit"] in [nil, "contain", "cover"] and
      Ritmica.Publication.Appearance.valid_frame?(wide) and
      Ritmica.Publication.Appearance.valid_frame?(narrow) and asset_exists?(form, kind, id)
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

  def private_variant(actor, org, form, id, variant) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, field} <- Map.fetch(@variants, variant) do
      Ritmica.OrganizationStorage.run(org, fn ->
        with {:ok, _} <- EditorScope.authorize_media(actor, org, form),
             do: bytes(form, id, field)
      end)
    else
      _ -> {:error, :not_found}
    end
  end

  def public_variant(org, form, id, variant) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, field} <- Map.fetch(@variants, variant) do
      PublishedForm.with_version({org, {:id, form}, nil}, fn company, page, version ->
        visible =
          case version.content["branch_ids"] do
            [branch] ->
              Ritmica.Organizations.booking_location(company.id, branch, false).booking_visible

            _ ->
              true
          end

        # Keep historical bytes for rollback, authorize only the current release.
        if visible and
             Enum.any?(@kinds, &(get_in(version.content, ["theme", "media", &1, "id"]) == id)) do
          bytes(page.id, id, field)
        else
          {:error, :not_found}
        end
      end)
    else
      _ -> {:error, :not_found}
    end
  end

  def published_reference?(form, id) do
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
end
