defmodule Ritmica.EmailAudit do
  @moduledoc false

  use Ecto.Schema

  schema "email_audit_events" do
    field(:account_id, :id)
    field(:organization_id, :id)
    field(:operation_id, Ecto.UUID)
    field(:purpose, :string)
    field(:outcome, :string)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def record(account, organization, id, purpose, outcome) do
    Ritmica.Repo.insert(%__MODULE__{
      account_id: account,
      organization_id: organization,
      operation_id: id,
      purpose: purpose,
      outcome: outcome
    })
  end
end
