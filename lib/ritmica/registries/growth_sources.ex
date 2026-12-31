defmodule Ritmica.Registries.Invitation do
  @moduledoc "Read-only invitations fields for Visits."
  use Ecto.Schema
  @schema_prefix "public"
  schema "invitations" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:role, Ecto.Enum, values: [:owner, :admin, :performer])
    field(:expires_at, :utc_datetime_usec)
    field(:accepted_at, :utc_datetime_usec)
    field(:revoked_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Registries.Growth.Segment do
  @moduledoc "Read-only customer_segments fields for Visits."
  use Ecto.Schema

  schema "customer_segments" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Registries.Growth.Campaign do
  @moduledoc "Read-only campaigns fields for Visits."
  use Ecto.Schema

  schema "campaigns" do
    field(:organization_id, :id)
    field(:scenario, :string)
    field(:rule_id, :id)
    field(:segment_id, :id)
    field(:channel, Ecto.Enum, values: [:push, :sms])
    field(:inserted_at, :utc_datetime_usec)
  end
end
