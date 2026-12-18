defmodule Ritmica.Payroll.Performer do
  @moduledoc "Read-only performers fields for Payroll."
  use Ecto.Schema

  schema "performers" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end
