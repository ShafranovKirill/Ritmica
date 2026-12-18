defmodule Ritmica.Access.Forms.Page do
  @moduledoc "Read-only publications fields for Access."
  use Ecto.Schema

  schema "publications" do
    field(:organization_id, :id)
    field(:slug, :string)
    field(:version_id, :id)
    field(:archived_at, :utc_datetime_usec)
    field(:default_path, :boolean, source: :legacy)
  end
end

defmodule Ritmica.Access.Forms.Version do
  @moduledoc "Read-only publication_versions fields for Access."
  use Ecto.Schema

  schema "publication_versions" do
    field(:organization_id, :id)
    field(:form_id, :id)
    field(:content, :map)
    field(:schema_version, :integer)
    field(:number, :integer)
  end
end

defmodule Ritmica.Access.Forms.Address do
  @moduledoc "Read-only site_addresses fields for Access."
  use Ecto.Schema
  @schema_prefix "public"
  schema "site_addresses" do
    field(:organization_id, :id)
    field(:host, :string)
    field(:permanent, :boolean)
  end
end
