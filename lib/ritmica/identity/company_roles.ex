defmodule Ritmica.Identity.CompanyRoles do
  @moduledoc "Company role definitions and revision for Identity."
  use Ecto.Schema
  @schema_prefix "public"
  schema "organizations" do
    field(:role_policies, :map)
    field(:name, :string)
    field(:mode, Ecto.Enum, values: [:master, :pro])
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.Identity.SetupStatus do
  @moduledoc "Read-only fields for Identity."
  use Ecto.Schema
  @schema_prefix "public"
  @primary_key {:organization_id, :id, autogenerate: false}
  schema "organization_profiles" do
    field(:setup_owner_id, :id)
  end
end
