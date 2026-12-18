defmodule Ritmica.Scheduling.StaffSearch.Membership do
  @moduledoc "Read-only fields for Scheduling.StaffSearch queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "memberships" do
    field(:organization_id, :id)
    field(:account_id, :id)
  end
end

defmodule Ritmica.Scheduling.StaffSearch.Credential do
  @moduledoc "Read-only fields for Scheduling.StaffSearch queries."
  use Ecto.Schema
  @schema_prefix "public"
  @primary_key {:account_id, :id, autogenerate: false}
  schema "workplace_credentials" do
    field(:address, :string, redact: true)
  end
end
