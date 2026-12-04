defmodule Ritmica.Customers.Consent do
  use Ecto.Schema
  import Ecto.Changeset

  schema "customer_consents" do
    field(:organization_id, :id)
    field(:customer_id, :id)
    field(:actor_id, :id)
    field(:purpose, :string)
    field(:policy_version, :string)
    field(:granted, :boolean)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(consent, attrs) do
    consent
    |> cast(attrs, [:purpose, :policy_version, :granted])
    |> validate_required([:purpose, :policy_version, :granted])
    |> validate_length(:purpose, max: 80)
    |> validate_length(:policy_version, max: 80)
  end
end
