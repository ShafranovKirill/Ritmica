defmodule Ritmica.Notes do
  @moduledoc "Internal notes that inherit access rules from their target objects."
  import Ecto.Query

  alias Ritmica.{Access, Audit, Catalog, Customers, Repo}
  alias Ritmica.Identity.Membership
  alias Ritmica.Notes.Note

  @target_fields %{
    branch: :branch_id,
    performer: :performer_id,
    service: :service_id,
    customer: :customer_id,
    booking: :booking_id,
    session: :session_id,
    series: :series_id
  }

  def create(actor, organization_id, {type, id}, attrs) do
    Access.run(actor, organization_id, :member, fn membership ->
      with {:ok, target} <- target(membership, type, id),
           field = Map.fetch!(@target_fields, type),
           note =
             struct!(Note, [
               {field, target.id},
               organization_id: organization_id,
               author_id: actor
             ]),
           {:ok, note} <- note |> Note.changeset(attrs) |> Repo.insert(),
           {:ok, _} <- Audit.record(actor, organization_id, "note.created", note.id) do
        {:ok, note}
      end
    end)
  end

  def list(actor, organization_id, {type, id}) do
    Access.run(actor, organization_id, :member, fn membership ->
      with {:ok, target} <- target(membership, type, id) do
        field = Map.fetch!(@target_fields, type)

        notes =
          Repo.all(
            from(n in Note,
              where: n.organization_id == ^organization_id and field(n, ^field) == ^target.id,
              order_by: n.id
            )
          )

        {:ok, notes}
      end
    end)
  end

  defp target(%Membership{role: role} = member, :branch, id) when role in [:owner, :admin],
    do: Access.branch(member, id)

  defp target(member, :customer, id), do: Customers.scoped_customer(member, id)

  defp target(member, type, id) when type in [:performer, :service],
    do: Catalog.note_target(member, type, id)

  defp target(member, :booking, id), do: Ritmica.Scheduling.Journal.note_target(member, id)

  defp target(member, type, id) when type in [:session, :series],
    do: Ritmica.Scheduling.note_target(member, type, id)

  defp target(_, _, _), do: {:error, :not_found}
end
