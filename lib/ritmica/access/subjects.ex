defmodule Ritmica.Access.Account do
  @moduledoc "Read-only fields for Access queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "accounts" do
    field(:operator, :boolean)
    field(:name, :string)
  end
end

defmodule Ritmica.Access.Session do
  @moduledoc "Read-only fields for Access queries."
  use Ecto.Schema
  @schema_prefix "public"
  @primary_key {:digest, :binary, autogenerate: false, redact: true}
  schema "workplace_sessions" do
    field(:operator_digest, :binary, redact: true)
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:expires_at, :utc_datetime_usec)
    field(:revoked_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Access.Policy do
  @moduledoc "Read-only fields for Access queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "organizations" do
    field(:role_policies, :map)
  end
end

defmodule Ritmica.Access.Staff do
  @moduledoc "Read-only fields for Access queries."
  use Ecto.Schema

  schema "performers" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:archived, :boolean)
    field(:dismissed_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Access.Grant do
  @moduledoc "Assigned rights read under a membership lock before applying company policies."
  use Ecto.Schema
  @schema_prefix "public"
  schema "memberships" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:role, Ecto.Enum, values: [:owner, :admin, :performer])
    field(:custom_role, :string)
    field(:role_profile, Ecto.Enum, values: [:reception])
    field(:all_branches, :boolean)
    field(:refund_payments, :boolean)
    field(:cancel_in_bulk, :boolean)
    field(:view_contacts, :boolean)
    field(:manage_notifications, :boolean)
    field(:revoked_at, :utc_datetime_usec)
  end
end
