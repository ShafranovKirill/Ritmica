defmodule Ritmica.Mail.Sources.Attempt do
  @moduledoc "Read-only fields for recipient and delivery checks."
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: false}
  schema "email_challenges" do
    field(:status, :string)
    field(:deliverable, :boolean)
    field(:expires_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Mail.Sources.Challenge do
  @moduledoc "Read-only fields for recipient and delivery checks."
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: false}
  @schema_prefix "public"
  schema "workplace_challenges" do
    field(:used_at, :utc_datetime_usec)
    field(:expires_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Mail.Sources.Invitation do
  @moduledoc "Read-only fields for recipient and delivery checks."
  use Ecto.Schema
  @schema_prefix "public"
  schema "invitations" do
    field(:account_id, :id)
    field(:revoked_at, :utc_datetime_usec)
    field(:accepted_at, :utc_datetime_usec)
    field(:expires_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Mail.Sources.EmailCredential do
  @moduledoc "Read-only fields for recipient and delivery checks."
  use Ecto.Schema
  @schema_prefix "public"
  schema "client_email_credentials" do
    field(:account_id, :id)
    field(:address, :string, redact: true)
    field(:version, Ecto.UUID)
    field(:revoked_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Mail.Sources.Customer do
  @moduledoc "Read-only fields for recipient and delivery checks."
  use Ecto.Schema

  schema "customers" do
    field(:organization_id, :id)
    field(:person_id, :id)
    field(:account_id, :id)
  end
end

defmodule Ritmica.Mail.Sources.Preference do
  @moduledoc "Read-only fields for recipient and delivery checks."
  use Ecto.Schema
  @primary_key {:customer_id, :id, autogenerate: false}
  schema "customer_email_contacts" do
    field(:organization_id, :id)
    field(:choice, :string)
    field(:address, :string, redact: true)
    field(:version, Ecto.UUID)
  end
end
