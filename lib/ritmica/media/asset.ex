defmodule Ritmica.Media.Asset do
  @moduledoc false

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @schema_prefix "public"

  schema "media_assets" do
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:performer_id, :id)
    field(:preset, :string)
    field(:preset_version, :integer)

    field(:status, Ecto.Enum,
      values: [:uploading, :uploaded, :pending, :ready, :failed, :superseded, :retired]
    )

    field(:mime_type, :string)
    field(:size, :integer)
    field(:crop, :map)
    field(:source_key, :string, redact: true)
    field(:staging_key, :string, redact: true)
    field(:source_etag, :string)
    field(:legacy_digest, :binary, redact: true)
    field(:variants, :map, default: %{})
    field(:error, :string)
    timestamps(type: :utc_datetime_usec)
  end
end
