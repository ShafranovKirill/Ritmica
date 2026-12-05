defmodule Ritmica.ClientLogin.Flow do
  @moduledoc false
  use Ecto.Schema

  schema "client_flows" do
    field(:organization_id, :id)
    field(:form_id, :id)
    field(:token_hash, :binary, redact: true)
    field(:return_to, :string, redact: true)
    field(:selection, :map)
    field(:attribution, :map, redact: true)
    field(:purpose, :string, default: "booking")
    field(:expires_at, :utc_datetime_usec)
    field(:account_id, :id)
    field(:session_version, :integer, default: 0, redact: true)
    field(:authenticated_at, :utc_datetime_usec)
    field(:authentication_method, Ecto.Enum, values: [:phone, :vk, :telegram, :email])
    field(:phone, :string, redact: true)
    field(:contact_source, Ecto.Enum, values: [:manual, :verified])
    field(:social_provider, Ecto.Enum, values: [:vk, :telegram])
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule Ritmica.ClientLogin.Attempt do
  @moduledoc false
  use Ecto.Schema

  schema "client_attempts" do
    field(:flow_id, :id)
    field(:provider, Ecto.Enum, values: [:vk, :telegram, :call, :sms])
    field(:state, :string, redact: true)
    field(:launch_hash, :binary, redact: true)
    field(:callback_hash, :binary, redact: true)
    field(:status, Ecto.Enum, values: [:pending, :verified, :superseded, :failed, :expired])
    field(:tries, :integer, default: 0)
    field(:polled_at, :utc_datetime_usec)
    field(:expires_at, :utc_datetime_usec)
    field(:phone, :string, redact: true)
    field(:code_digest, :binary, redact: true)
    field(:provider_data, :map, default: %{}, redact: true)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule Ritmica.ClientLogin.Credential do
  @moduledoc false
  use Ecto.Schema

  schema "client_credentials" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:provider, Ecto.Enum, values: [:vk, :telegram, :phone])
    field(:subject, :string, redact: true)
  end
end
