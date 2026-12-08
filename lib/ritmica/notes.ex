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
    Access.run(actor, organization_id, :write_notes, fn membership ->
      with :ok <- writable_target(membership, type),
           {:ok, target} <- target(membership, type, id),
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

  defp writable_target(%Membership{role: :performer}, type) when type in [:service, :series],
    do: {:error, :forbidden}

  defp writable_target(_, _), do: :ok

  def list(actor, organization_id, {type, id}) do
    Access.run(actor, organization_id, :notes, fn membership ->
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

  def booking_notes(actor, org, id), do: named_notes(actor, org, {:booking, id})
  def session_notes(actor, org, id), do: named_notes(actor, org, {:session, id})
  def customer_notes(actor, org, id), do: named_notes(actor, org, {:customer, id})

  defp named_notes(actor, org, {type, id}) do
    field = Map.fetch!(@target_fields, type)

    Access.run(actor, org, :notes, fn member ->
      with {:ok, _} <- target(member, type, id) do
        {:ok,
         Repo.all(
           from(n in Note,
             left_join: a in Ritmica.Identity.Account,
             on: a.id == n.author_id,
             where: n.organization_id == ^org and field(n, ^field) == ^id,
             order_by: [desc: n.id],
             select: %{
               body: n.body,
               author_id: n.author_id,
               author: a.name,
               inserted_at: n.inserted_at
             }
           )
         )}
      end
    end)
  end

  def create_booking_note(actor, org, id, body, key),
    do: create_once(actor, org, {:booking, id}, body, key)

  def create_session_note(actor, org, id, body, key),
    do: create_once(actor, org, {:session, id}, body, key)

  def create_customer_note(actor, org, id, body, key),
    do: create_once(actor, org, {:customer, id}, body, key)

  defp create_once(actor, org, {type, id}, body, key)
       when is_binary(body) and byte_size(body) <= 20_000 do
    if String.valid?(body) && !String.contains?(body, <<0>>) do
      Access.run_locked(actor, org, :write_notes, "FOR SHARE", fn member ->
        with {:ok, _} <- target(member, type, id) do
          Ritmica.Scheduling.Command.run(
            org,
            "#{type}_note",
            key,
            {actor, id, body},
            fn ->
              with {:ok, note} <- create(actor, org, {type, id}, %{body: body}),
                   do: {:ok, [note.id]}
            end,
            &{:ok, &1}
          )
        end
      end)
    else
      {:error, :invalid_input}
    end
  end

  defp create_once(_, _, _, _, _), do: {:error, :invalid_input}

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
