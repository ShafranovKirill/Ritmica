defmodule Ritmica.Identity.StaffLink do
  @moduledoc "Employment link for invitations and dismissals for Identity."
  use Ecto.Schema

  schema "performers" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:archived, :boolean)
    field(:dismissed_at, :utc_datetime_usec)
    field(:thumbnail_data, :string)
    timestamps(type: :utc_datetime_usec)
  end
end
