defmodule Ritmica.CRM.Sources.Pass do
  @moduledoc "Read-only visit_passes fields for Growth."
  use Ecto.Schema

  schema "visit_passes" do
    field(:organization_id, :id)
    field(:customer_id, :id)
    field(:available, :integer)
    field(:expires_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.CRM.Sources.Branch do
  @moduledoc "Read-only branches fields for Growth."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
    field(:time_zone, :string)
  end
end

defmodule Ritmica.CRM.Sources.Service do
  @moduledoc "Read-only services fields for Growth."
  use Ecto.Schema

  schema "services" do
    field(:organization_id, :id)
  end
end
