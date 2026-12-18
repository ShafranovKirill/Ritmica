defmodule Ritmica.Catalog.StaffSources.Account do
  @moduledoc false
  use Ecto.Schema
  @schema_prefix "public"
  schema "accounts" do
    field(:name, :string)
  end
end

defmodule Ritmica.Catalog.StaffSources.Membership do
  @moduledoc "Assigned profile for displaying current and dismissed team members."
  use Ecto.Schema
  @schema_prefix "public"
  schema "memberships" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:custom_role, :string)
    field(:role_profile, Ecto.Enum, values: [:reception])
    field(:role, Ecto.Enum, values: [:owner, :admin, :performer])
    field(:all_branches, :boolean)
    field(:revoked_at, :utc_datetime_usec)
    field(:dismissed_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Catalog.StaffSources.Invitation do
  @moduledoc "Profile of a pending invitation, without tokens or private credentials."
  use Ecto.Schema
  @schema_prefix "public"
  schema "invitations" do
    field(:organization_id, :id)
    field(:performer_id, :id)
    field(:studio_performer_id, :id)
    field(:custom_role, :string)
    field(:role_profile, Ecto.Enum, values: [:reception])
    field(:role, Ecto.Enum, values: [:owner, :admin, :performer])
    field(:expires_at, :utc_datetime_usec)
    field(:accepted_at, :utc_datetime_usec)
    field(:revoked_at, :utc_datetime_usec)
  end
end
