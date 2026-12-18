defmodule Ritmica.Organizations.SetupSources.Membership do
  @moduledoc "Read-only fields for Organizations.SetupSources queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "memberships" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:role, Ecto.Enum, values: [:owner, :admin, :performer])
    field(:role_profile, Ecto.Enum, values: [:reception])
    field(:custom_role, :string)
    field(:all_branches, :boolean)
    field(:view_contacts, :boolean)
    field(:refund_payments, :boolean)
    field(:manage_notifications, :boolean)
    field(:revoked_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Organizations.SetupSources.Account do
  @moduledoc "Read-only fields for Organizations.SetupSources queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "accounts" do
    field(:operator, :boolean)
    field(:name, :string)
  end
end

defmodule Ritmica.Organizations.SetupSources.Credential do
  @moduledoc "Read-only fields for Organizations.SetupSources queries."
  use Ecto.Schema
  @schema_prefix "public"
  @primary_key {:account_id, :id, autogenerate: false}
  schema "workplace_credentials" do
    field(:address, :string, redact: true)
  end
end

defmodule Ritmica.Organizations.SetupSources.Attempt do
  @moduledoc "Read-only fields for Organizations.SetupSources queries."
  use Ecto.Schema

  schema "payment_attempts" do
    field(:organization_id, :id)
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
    field(:updated_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Organizations.SetupSources.Refund do
  @moduledoc "Read-only fields for Organizations.SetupSources queries."
  use Ecto.Schema

  schema "payment_refunds" do
    field(:organization_id, :id)
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
    field(:updated_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Organizations.SetupSources.Receipt do
  @moduledoc "Read-only fields for Organizations.SetupSources queries."
  use Ecto.Schema

  schema "payment_receipts" do
    field(:organization_id, :id)
    field(:status, Ecto.Enum, values: [:pending, :succeeded, :canceled, :review])
    field(:updated_at, :utc_datetime_usec)
  end
end
