defmodule Ritmica.CRM.Nightly.OwnerGrant do
  @moduledoc "Read-only fields for CRM.Nightly queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "memberships" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:role, Ecto.Enum, values: [:owner, :admin, :performer])
    field(:revoked_at, :utc_datetime_usec)
  end
end
