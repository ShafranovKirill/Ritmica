defmodule Ritmica.Reports.Directory.Service do
  @moduledoc "Read-only services fields for Reports.Directory."
  use Ecto.Schema

  schema "services" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:category_id, :id)
  end
end

defmodule Ritmica.Reports.Directory.Performer do
  @moduledoc "Read-only performers fields for Reports.Directory."
  use Ecto.Schema

  schema "performers" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:thumbnail_data, :string)
  end
end

defmodule Ritmica.Reports.Directory.Organization do
  @moduledoc "Read-only organizations fields for Reports.Directory."
  use Ecto.Schema
  @schema_prefix "public"
  schema "organizations" do
    field(:renewal_tracking_since, :utc_datetime_usec)
  end
end
