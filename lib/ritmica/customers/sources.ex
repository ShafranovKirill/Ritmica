defmodule Ritmica.Customers.Sources.Membership do
  @moduledoc "Read-only fields for Customers.Sources queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "memberships" do
    field(:organization_id, :id)
    field(:account_id, :id)
  end
end

defmodule Ritmica.Customers.Sources.Account do
  @moduledoc "Read-only fields for Customers.Sources queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "accounts" do
    field(:name, :string)
  end
end

defmodule Ritmica.Customers.Sources.Branch do
  @moduledoc "Read-only fields for Customers.Sources queries."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
  end
end

defmodule Ritmica.Customers.Sources.Preference do
  @moduledoc "Read-only fields for Customers.Sources queries."
  use Ecto.Schema

  @primary_key {:customer_id, :id, autogenerate: false}
  schema "customer_email_contacts" do
    field(:organization_id, :id)
    field(:choice, :string)
    field(:address, :string, redact: true)
  end
end

defmodule Ritmica.Customers.Sources.Email do
  @moduledoc "Read-only fields for Customers.Sources queries."
  use Ecto.Schema
  @schema_prefix "public"
  schema "client_email_credentials" do
    field(:account_id, :id)
    field(:address, :string, redact: true)
    field(:revoked_at, :utc_datetime_usec)
  end
end
