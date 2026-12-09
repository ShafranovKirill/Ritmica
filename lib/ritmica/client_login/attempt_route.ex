defmodule Ritmica.ClientLogin.AttemptRoute do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  alias Ritmica.Channels.Tokens

  @schema_prefix "platform"
  @primary_key {:state, :string, autogenerate: false, redact: true}
  schema "client_attempt_routes" do
    field(:provider, Ecto.Enum, values: [:vk, :telegram, :call, :sms])
    field(:organization_id, :id)
    field(:attempt_id, :id)
    field(:launch_hash, :binary, redact: true)
    field(:phone_hash, :binary, redact: true)
    field(:inserted_at, :utc_datetime_usec)
    field(:expires_at, :utc_datetime_usec)
  end

  def register(org, attempt) do
    Repo.insert(%__MODULE__{
      state: attempt.state,
      provider: attempt.provider,
      organization_id: org,
      attempt_id: attempt.id,
      phone_hash: attempt.phone && Tokens.hash(attempt.phone),
      inserted_at: attempt.inserted_at,
      expires_at: attempt.expires_at
    })
  end

  def put_launch(state, hash) do
    case Repo.update_all(from(r in __MODULE__, where: r.state == ^state),
           set: [launch_hash: hash]
         ) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  def launch(hash), do: lookup(launch_hash: hash)
  def callback(provider, state), do: lookup(provider: provider, state: state)

  defp lookup(filters) do
    query = from(r in __MODULE__, where: r.expires_at > ^DateTime.utc_now())
    Access.found(Repo.get_by(query, filters))
  end

  def recent_phone_count(phone, cutoff) do
    digest = Tokens.hash(phone)

    Repo.aggregate(
      from(r in __MODULE__, where: r.phone_hash == ^digest and r.inserted_at > ^cutoff),
      :count
    )
  end
end
