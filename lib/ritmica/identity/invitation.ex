defmodule Ritmica.Identity.Invitation do
  use Ecto.Schema

  @schema_prefix "public"
  schema "invitations" do
    field(:organization_id, :id)
    field(:custom_role, :string)
    field(:role_profile, Ecto.Enum, values: [:reception])
    field(:all_branches, :boolean, default: false)
    field(:account_id, :id)
    field(:performer_id, :id)
    field(:studio_performer_id, :id)
    field(:invited_by_id, :id)
    field(:role, Ecto.Enum, values: Ritmica.Identity.Membership.roles())
    field(:view_contacts, :boolean, default: false)
    field(:token_hash, :binary, redact: true)
    field(:expires_at, :utc_datetime_usec)
    field(:accepted_at, :utc_datetime_usec)
    field(:revoked_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end
