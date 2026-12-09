defmodule Ritmica.DataExchange.ImportExecution do
  @moduledoc false
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Bookings, Customers, DataExchange, OrganizationJobs, Repo}
  alias Ritmica.DataExchange.Spreadsheet
  import Ritmica.DataExchange.Policy, only: [authorize: 5]

  @doc false
  def process(id) do
    case Repo.get(DataExchange, id, prefix: "public") do
      %{organization_id: org} -> process(org, id)
      nil -> :ok
    end
  end

  def process(org, id) do
    loaded =
      OrganizationJobs.transaction(org, fn ->
        {:ok, Repo.get_by(DataExchange, id: id, organization_id: org, operation: :import)}
      end)

    case loaded do
      {:ok, %{result: %{"status" => "pending"}} = file} ->
        case Spreadsheet.read_rows(file.kind, file.content) do
          {:ok, rows} -> process_rows(file, rows)
          {:error, _} -> finish(file, "invalid_workbook")
        end

      {:ok, _} ->
        :ok

      other ->
        OrganizationJobs.result(other)
    end
  end

  defp process_rows(file, rows) do
    remaining =
      Enum.reject(rows, fn {n, _} -> Map.has_key?(file.result["rows"], to_string(n)) end)

    batch = Enum.take(remaining, 50)

    result =
      Enum.reduce_while(batch, :ok, fn {number, row}, :ok ->
        case process_row(file, to_string(number), row) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)

    case result do
      :ok ->
        if length(remaining) > length(batch), do: {:snooze, 1}, else: finish(file, "complete")

      {:error, reason} when reason in [:forbidden, :not_found] ->
        {:cancel, :import_access_revoked}

      error ->
        OrganizationJobs.result(error)
    end
  end

  defp process_row(file, number, row) do
    result =
      authorize(file.actor_id, file.organization_id, file.branch_id, file.kind, fn _, _ ->
        current = lock_file(file.id)

        if Map.has_key?(current.result["rows"], number) do
          {:ok, nil}
        else
          with {:ok, id} <- apply_row(file, number, row) do
            save_row(current, number, %{"id" => id})
          else
            {:error, reason} -> {:error, {:row, row_error(reason)}}
          end
        end
      end)

    case result do
      {:ok, _} ->
        :ok

      {:error, {:row, reason}} ->
        authorize(file.actor_id, file.organization_id, file.branch_id, file.kind, fn _, _ ->
          current = lock_file(file.id)

          if Map.has_key?(current.result["rows"], number),
            do: {:ok, nil},
            else: save_row(current, number, %{"error" => reason})
        end)
        |> unwrap()

      error ->
        error
    end
  end

  defp save_row(file, number, result) do
    Repo.update(change(file, result: put_in(file.result, ["rows", number], result)))
  end

  defp finish(file, status) do
    authorize(file.actor_id, file.organization_id, file.branch_id, file.kind, fn _, _ ->
      file = lock_file(file.id)
      Repo.update(change(file, result: Map.put(file.result, "status", status), content: nil))
    end)
    |> unwrap()
  end

  defp lock_file(id),
    do: Repo.one!(from(f in DataExchange, where: f.id == ^id, lock: "FOR NO KEY UPDATE"))

  defp unwrap({:ok, _}), do: :ok
  defp unwrap(error), do: error

  defp apply_row(%{kind: :customers} = file, _, {:ok, [name, phone]}) do
    with {:ok, customer} <-
           Customers.create(file.actor_id, file.organization_id, file.branch_id, %{
             name: name,
             phone: phone
           }) do
      {:ok, customer.id}
    end
  end

  defp apply_row(
         %{kind: :bookings} = file,
         number,
         {:ok, [customer, service, performer, starts, session]}
       ) do
    with {:ok, customer} <- positive_id(customer),
         {:ok, selection} <- selection(file.branch_id, service, performer, starts, session),
         {:ok, [id]} <-
           Bookings.book(
             file.actor_id,
             file.organization_id,
             "xlsx-#{file.id}-#{number}",
             customer,
             [selection]
           ) do
      {:ok, id}
    end
  end

  defp apply_row(_, _, _), do: {:error, :invalid_cells}

  defp selection(branch, "", "", "", session) do
    with {:ok, id} <- positive_id(session), do: {:ok, %{branch_id: branch, session_id: id}}
  end

  defp selection(branch, service, performer, starts, "") do
    with {:ok, service} <- positive_id(service),
         {:ok, performer} <- positive_id(performer),
         {:ok, datetime, _} <- DateTime.from_iso8601(starts) do
      {:ok,
       %{branch_id: branch, service_id: service, performer_id: performer, starts_at: datetime}}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp selection(_, _, _, _, _), do: {:error, :invalid_selection}

  defp positive_id(value) when byte_size(value) in 1..19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_id}
    end
  end

  defp positive_id(_), do: {:error, :invalid_id}

  defp row_error(%Ecto.Changeset{errors: errors}),
    do: "invalid_" <> (errors |> Keyword.keys() |> Enum.map_join("_", &Atom.to_string/1))

  defp row_error({:unavailable, _}), do: "unavailable"
  defp row_error(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp row_error(_), do: "invalid_row"
end
