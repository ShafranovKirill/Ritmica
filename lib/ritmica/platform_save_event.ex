defmodule Ritmica.PlatformIntegrations.SaveEvent do
  @moduledoc "Read-only fields for Delivery."
  use Ecto.Schema

  schema "audit_events" do
    field(:organization_id, :id)
    field(:action, :string)
  end
end
