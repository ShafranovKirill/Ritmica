defmodule Ritmica.Notes do
  @moduledoc "Internal notes that inherit access rules from their target objects."
  import Ecto.Query

  alias Ritmica.{Access, Audit, Catalog, Customers, Permissions, Repo}
  alias Ritmica.Notes.Note

  @target_fields %{
    branch: :branch_id,
    performer: :performer_id,
    service: :service_id,
    customer: :customer_id,
    booking: :booking_id,
    session: :session_id,
    series: :series_id,
    pass: :pass_id,
    certificate: :certificate_id
  }

  @note_keys %{
    branch: :location_notes,
    performer: :performer_notes,
    service: :service_notes,
    customer: :customer_notes,
    booking: :booking_notes,
    session: :session_notes,
    series: :series_notes,
    pass: :pass_notes,
    certificate: :certificate_notes
  }

  defp related(rows, type, object) do
    source = if type == :branch, do: :location, else: type
    Ritmica.Visits.Relations.rows(rows, Map.fetch!(@note_keys, type), {source, object.id}, :note)
  end

  def target_fields, do: @target_fields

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

  defp writable_target(%Access{role: :performer}, type) when type in [:service, :series],
    do: {:error, :forbidden}

  defp writable_target(_, _), do: :ok

  def list(actor, org, {type, id}) do
    Access.run(actor, org, :notes, fn member ->
      with {:ok, object} <- target(member, type, id) do
        {:ok,
         Repo.all(from(n in scoped(org, type, object), order_by: n.id)) |> related(type, object)}
      end
    end)
  end

  # Authorize the local card first. Only the notes query spans linked branch records.
  defp scoped(org, :customer, customer) do
    links = Customers.person_ids(org, customer.id)

    from(n in Note,
      where:
        n.organization_id == ^org and n.customer_id in subquery(links) and is_nil(n.deleted_at)
    )
  end

  defp scoped(org, type, object) do
    key = Map.fetch!(@target_fields, type)

    from(n in Note,
      where: n.organization_id == ^org and field(n, ^key) == ^object.id and is_nil(n.deleted_at)
    )
  end

  def booking_notes(actor, org, id), do: named_notes(actor, org, {:booking, id})
  def session_notes(actor, org, id), do: named_notes(actor, org, {:session, id})
  def customer_notes(actor, org, id), do: named_notes(actor, org, {:customer, id})

  defp named_notes(actor, org, {type, id}) do
    Access.run(actor, org, :notes, fn member ->
      with {:ok, object} <- target(member, type, id) do
        {:ok, Repo.all(named(scoped(org, type, object))) |> related(type, object)}
      end
    end)
  end

  defp named(query) do
    from(n in query,
      left_join: a in Ritmica.Scheduling.Directory.Author,
      on: a.id == n.author_id,
      order_by: [desc: n.id],
      select: %{
        id: n.id,
        revision: n.revision,
        body: n.body,
        author_id: n.author_id,
        author: a.name,
        inserted_at: n.inserted_at
      }
    )
  end

  def page(actor, org, {type, id}, before_id) do
    Access.run(actor, org, :notes, fn member ->
      with {:ok, object} <- target(member, type, id) do
        query = scoped(org, type, object)
        query = if before_id, do: where(query, [n], n.id < ^before_id), else: query
        rows = Repo.all(from(n in named(query), limit: 21)) |> related(type, object)

        write =
          Permissions.available?(member, :write_notes) && writable_target(member, type) == :ok

        {:ok,
         %{
           rows: Enum.take(rows, 20),
           more?: length(rows) > 20,
           write?: write,
           moderate?: write && Permissions.available?(member, :manage_notes)
         }}
      end
    end)
  end

  def change(actor, org, {type, id}, note_id, revision, operation) do
    Access.run_locked(actor, org, :write_notes, "FOR SHARE", fn member ->
      with true <- Permissions.available?(member, :notes),
           :ok <- writable_target(member, type),
           {:ok, object} <- target(member, type, id),
           %Note{} = note <-
             Repo.one(
               from(n in scoped(org, type, object), where: n.id == ^note_id, lock: "FOR UPDATE")
             ),
           true <- note.author_id == actor or Permissions.available?(member, :manage_notes),
           :ok <- if(note.revision == revision, do: :ok, else: {:error, :stale}),
           {:ok, updated} <- update_note(note, operation) do
        {:ok, updated}
      else
        nil -> {:error, :not_found}
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp update_note(note, :delete) do
    note
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(), revision: note.revision + 1)
    |> Repo.update()
  end

  defp update_note(note, {:edit, body}) when is_binary(body) and byte_size(body) <= 20_000 do
    if String.valid?(body) && !String.contains?(body, <<0>>) do
      note
      |> Note.changeset(%{body: body})
      |> Ecto.Changeset.put_change(:revision, note.revision + 1)
      |> Repo.update()
    else
      {:error, :invalid_input}
    end
  end

  defp update_note(_, _), do: {:error, :invalid_input}

  def create_booking_note(actor, org, id, body, key),
    do: create_once(actor, org, {:booking, id}, body, key)

  def create_session_note(actor, org, id, body, key),
    do: create_once(actor, org, {:session, id}, body, key)

  def create_customer_note(actor, org, id, body, key),
    do: create_once(actor, org, {:customer, id}, body, key)

  def create_once(actor, org, {type, id}, body, key)
      when is_binary(body) and byte_size(body) <= 20_000 do
    if String.valid?(body) && !String.contains?(body, <<0>>) do
      Access.run_locked(actor, org, :write_notes, "FOR SHARE", fn member ->
        with {:ok, _} <- target(member, type, id) do
          Ritmica.Command.run(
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

  def create_once(_, _, _, _, _), do: {:error, :invalid_input}

  defp target(%Access{role: role} = member, :branch, id) when role in [:owner, :admin],
    do: Access.branch(member, id)

  defp target(member, :customer, id), do: Customers.scoped_customer(member, id)

  defp target(member, type, id) when type in [:performer, :service],
    do: Catalog.note_target(member, type, id)

  defp target(member, :booking, id), do: Ritmica.Scheduling.Journal.note_target(member, id)

  defp target(member, type, id) when type in [:session, :series],
    do: Ritmica.Scheduling.note_target(member, type, id)

  defp target(member, type, id) when type in [:pass, :certificate] and is_integer(id) do
    Ritmica.Payments.BenefitCard.note_target(member, type, id)
  end

  defp target(_, _, _), do: {:error, :not_found}
end
