defmodule Ritmica.Certificates.Profile do
  @moduledoc "Read-only fields for Money."
  use Ecto.Schema
  @schema_prefix "public"
  @primary_key {:organization_id, :id, autogenerate: false}
  schema "organization_profiles" do
    field(:logo_url, :string)
    field(:setup_owner_id, :id)
  end
end

defmodule Ritmica.Certificates.Location do
  @moduledoc "Read-only fields for Money."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
    field(:time_zone, :string)
  end
end

defmodule Ritmica.Certificates.Service do
  @moduledoc "Read-only fields for Money."
  use Ecto.Schema

  schema "services" do
    field(:organization_id, :id)
  end
end
