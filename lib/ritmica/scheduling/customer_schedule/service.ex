defmodule Ritmica.Scheduling.CustomerSchedule.Service do
  @moduledoc "Read-only services projection for Scheduling."
  use Ecto.Schema

  schema "services" do
    field(:organization_id, :id)
    field(:pass_required, :boolean)
  end
end
