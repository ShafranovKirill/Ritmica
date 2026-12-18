defmodule Ritmica.Publication.Page do
  use Ecto.Schema

  schema "publications" do
    field(:organization_id, :id)
    field(:slug, :string, default: "form")
    field(:name, :string, default: "Основная форма")
    # The original database column records the permanent /form address.
    field(:default_path, :boolean, source: :legacy, default: true)
    field(:archived_at, :utc_datetime_usec)
    field(:schema_version, :integer, default: 1)
    field(:draft, :map)
    field(:version_id, :id)
    field(:revision, :integer, default: 1)
    field(:ready_revision, :integer)
    field(:ready_by, :id)
    field(:ready_at, :utc_datetime_usec)
    field(:ready_source, :string)
    field(:ready_reason, :string, redact: true)
    field(:draft_by, :id)
    field(:draft_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Publication.Version do
  use Ecto.Schema

  schema "publication_versions" do
    field(:organization_id, :id)
    field(:form_id, :id)
    field(:number, :integer)
    field(:schema_version, :integer, default: 1)
    field(:content, :map)
    field(:draft_revision, :integer)
    field(:release_key, :string, redact: true)
    field(:release_actor_id, :id)
    field(:release_url, :string)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
