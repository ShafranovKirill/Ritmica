defmodule Ritmica.Identity.Membership do
  use Ecto.Schema

  @roles [:owner, :admin, :performer]
  def roles, do: @roles

  @schema_prefix "public"
  schema "memberships" do
    field(:organization_id, :id)
    field(:custom_role, :string)
    field(:role_policies, :map, virtual: true, default: %{})
    field(:assigned_role, Ecto.Enum, values: @roles, virtual: true)
    field(:role_profile, Ecto.Enum, values: [:reception])
    field(:organization_scope, :boolean, virtual: true, default: false)
    field(:all_branches, :boolean, default: false)
    field(:account_id, :id)
    field(:role, Ecto.Enum, values: @roles)
    field(:refund_payments, :boolean, default: false)
    field(:cancel_in_bulk, :boolean, default: false)
    field(:view_contacts, :boolean, default: false)
    field(:manage_notifications, :boolean, default: false)
    field(:dismissed_at, :utc_datetime_usec)
    field(:revoked_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end
