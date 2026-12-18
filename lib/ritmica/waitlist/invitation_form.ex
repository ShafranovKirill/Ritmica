defmodule Ritmica.Waitlist.InvitationForm do
  @moduledoc "Check the permanent invitation route without loading the form or its contents."
  use Ecto.Schema
  import Ecto.Query

  schema "publications" do
    field(:organization_id, :id)
    field(:default_path, :boolean, source: :legacy)
    field(:archived_at, :utc_datetime_usec)
    field(:version_id, :id)
  end

  defmodule Version do
    use Ecto.Schema

    schema "publication_versions" do
      field(:organization_id, :id)
      field(:form_id, :id)
    end
  end

  def published?(org) do
    Ritmica.Repo.exists?(
      from(p in __MODULE__,
        join: v in Version,
        on: v.id == p.version_id and v.form_id == p.id and v.organization_id == p.organization_id,
        where: p.organization_id == ^org and p.default_path and is_nil(p.archived_at)
      )
    )
  end
end
