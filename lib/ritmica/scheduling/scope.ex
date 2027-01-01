defmodule Ritmica.Scheduling.Scope do
  @moduledoc """
  Staff scope comes from current membership. A client scope takes an authenticated
  account ID from the server entry point and resolves explicitly linked cards only.
  """
  import Ecto.Query

  alias Ritmica.{Access, Repo}
  defdelegate lock_performers(org, ids, mode, opts \\ []), to: Ritmica.Catalog.ScheduleStaff
  defdelegate public_organization(slug), to: Ritmica.Organizations.Directory
  defdelegate allow_public(org), to: Ritmica.Organizations.Directory

  defdelegate branch(scope, org, id, mode \\ :read, opts \\ []),
    to: Ritmica.Organizations.Directory,
    as: :schedule_branch

  defdelegate with_schedule_mode(query), to: Ritmica.Organizations.Directory

  def performer_allowed?(%Access{} = member, id) do
    not Ritmica.Permissions.own_only?(member) or
      Repo.exists?(from(p in performers(member), where: p.id == ^id))
  end

  def performer_allowed?(_, _), do: true

  defdelegate performers(member), to: Ritmica.Catalog.ScheduleStaff
  defdelegate assigned_all?(member, branch, locked), to: Ritmica.Catalog.ScheduleStaff
  defdelegate assigned?(branch, performer_id), to: Ritmica.Catalog.ScheduleStaff
  defdelegate lock_linked(scope, organization_id, ids), to: Ritmica.Customers.BookingAccess
  defdelegate customer(scope, organization_id, id), to: Ritmica.Customers.BookingAccess
end
