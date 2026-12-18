defmodule Ritmica.Scheduling.Directory.Service do
  @moduledoc "Read-only projection for joins in the current organization route."
  use Ecto.Schema

  schema "services" do
    field(:organization_id, :id)
    field(:category_id, :id)
    field(:name, :string)
    field(:service_type, :string, default: "individual")
  end
end

defmodule Ritmica.Scheduling.Directory.Category do
  @moduledoc "Read-only projection for joins in the current organization route."
  use Ecto.Schema

  schema "service_categories" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Scheduling.Directory.Performer do
  @moduledoc "Read-only projection for joins in the current organization route."
  use Ecto.Schema

  schema "performers" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:thumbnail_data, :string)
    field(:position, :string)
    field(:specialization, :string)
    field(:dismissed_at, :utc_datetime_usec)
    field(:archived, :boolean, default: false)
  end
end

defmodule Ritmica.Scheduling.Directory.Space do
  @moduledoc "Read-only projection for joins in the current organization route."
  use Ecto.Schema

  schema "branch_spaces" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:name, :string)
    field(:color, :string)
    field(:mode, Ecto.Enum, values: [:exclusive, :shared], default: :exclusive)
    field(:capacity, :integer)
    field(:archived_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Scheduling.Directory.Customer do
  @moduledoc "Visit and waitlist joins under the authorized branch and contact scope."
  use Ecto.Schema

  schema "customers" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:person_id, :id)
    field(:name, :string)
    field(:phone, :string, redact: true)
    field(:contact_email, :string, redact: true)
  end
end
