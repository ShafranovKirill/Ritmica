defmodule Ritmica.Organizations.Organization do
  use Ecto.Schema
  import Ecto.Changeset

  @reserved_slugs ~w(admin api app assets auth cdn dashboard health mail operator panel ritmica static status support www)

  @block_keys Ritmica.BlockKeys.block_keys()
  def block_keys, do: @block_keys
  def reserved_slug?(name), do: name in @reserved_slugs

  @schema_prefix "public"
  schema "organizations" do
    field(:role_policies, :map, default: %{})
    field(:mode, Ecto.Enum, values: [:master, :pro], default: :pro)
    field(:translations, :map, load_in_query: false)
    field(:name, :string)
    field(:booking_english, :boolean, load_in_query: false)
    field(:slug, :string)
    field(:created_by_id, :id)
    field(:creation_key, :string, redact: true)
    field(:creation_fingerprint, :binary, redact: true)
    field(:enabled_blocks, {:array, Ecto.Enum}, values: @block_keys, default: [])
    field(:renewal_tracking_since, :utc_datetime_usec, read_after_writes: true)
    field(:catalog_public, :boolean, default: false)
    field(:primary_form_id, :id)
    field(:requested_site_slug, :string)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(organization, attrs) do
    organization
    |> Ritmica.TextValidation.cast_text(attrs, [:name, :slug, :mode], name: 160, slug: 63)
    |> validate_required(:mode)
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
    |> update_change(:slug, &normalize_slug/1)
    |> validate_required([:name, :slug])
    |> validate_length(:name, max: 160)
    |> validate_length(:slug, max: 63)
    |> validate_format(:slug, ~r/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/)
    |> validate_exclusion(:slug, @reserved_slugs)
    |> unique_constraint(:slug)
  end

  def normalize_slug(nil), do: nil
  def normalize_slug(slug), do: slug |> String.trim() |> String.downcase()
end
