defmodule Ritmica.Organizations.Organization do
  use Ecto.Schema
  import Ecto.Changeset

  @reserved_slugs ~w(admin api app assets auth cdn dashboard health mail operator panel ritmica static status support www)

  @block_keys [
    :online_booking,
    :group_classes,
    :payments,
    :passes_and_gift_cards,
    :crm,
    :advertising,
    :reports_and_payroll
  ]

  def block_keys, do: @block_keys
  def reserved_slug?(name), do: name in @reserved_slugs

  @schema_prefix "public"
  schema "organizations" do
    field(:role_policies, :map, default: %{})
    field(:mode, Ecto.Enum, values: [:master, :pro], default: :pro)
    field(:name, :string)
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
    |> cast(attrs, [:name, :slug, :mode])
    |> validate_required(:mode)
    |> update_change(:name, &String.trim/1)
    |> update_change(:slug, &normalize_slug/1)
    |> validate_required([:name, :slug])
    |> validate_length(:name, max: 160)
    |> validate_length(:slug, max: 63)
    |> validate_format(:slug, ~r/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/)
    |> validate_exclusion(:slug, @reserved_slugs)
    |> unique_constraint(:slug)
  end

  def normalize_slug(slug), do: slug |> String.trim() |> String.downcase()
end
