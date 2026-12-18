defmodule Ritmica.Payments.Directory.Author do
  @moduledoc "Read-only accounts fields for Money."
  use Ecto.Schema
  @schema_prefix "public"
  schema "accounts" do
    field(:name, :string)
  end
end

defmodule Ritmica.Payments.Directory.Customer do
  @moduledoc "Read-only customers fields for Money."
  use Ecto.Schema

  schema "customers" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:person_id, :id)
    field(:branch_id, :id)
  end
end

defmodule Ritmica.Payments.Directory.Contact do
  @moduledoc "Read-only customers fields for Money."
  use Ecto.Schema

  schema "customers" do
    field(:organization_id, :id)
    field(:phone, :string, redact: true)
  end
end

defmodule Ritmica.Payments.Directory.Page do
  @moduledoc "Read-only publications fields for Money."
  use Ecto.Schema

  schema "publications" do
    field(:organization_id, :id)
    field(:slug, :string)
    field(:version_id, :id)
  end
end

defmodule Ritmica.Payments.Directory.Version do
  @moduledoc "Read-only publication_versions fields for Money."
  use Ecto.Schema

  schema "publication_versions" do
    field(:organization_id, :id)
    field(:form_id, :id)
    field(:content, :map)
  end
end

defmodule Ritmica.Payments.Directory.Organization do
  @moduledoc "Read-only organizations fields for Money."
  use Ecto.Schema
  @schema_prefix "public"
  schema "organizations" do
    field(:slug, :string)
  end
end
