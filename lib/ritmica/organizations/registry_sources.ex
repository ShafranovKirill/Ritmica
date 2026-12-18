defmodule Ritmica.Organizations.RegistrySources.Page do
  @moduledoc "Read-only fields for Organizations.RegistrySources queries."
  use Ecto.Schema

  schema "publications" do
    field(:organization_id, :id)
    field(:version_id, :id)
    field(:archived_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Organizations.RegistrySources.Version do
  @moduledoc "Read-only fields for Organizations.RegistrySources queries."
  use Ecto.Schema

  schema "publication_versions" do
    field(:form_id, :id)
    field(:organization_id, :id)
    field(:release_url, :string)
  end
end

defmodule Ritmica.Organizations.RegistrySources.Owner do
  @moduledoc "Read-only fields for Organizations.RegistrySources queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "memberships" do
    field(:organization_id, :id)
    field(:revoked_at, :utc_datetime_usec)
    field(:role, Ecto.Enum, values: [:owner, :admin, :performer])
  end
end
