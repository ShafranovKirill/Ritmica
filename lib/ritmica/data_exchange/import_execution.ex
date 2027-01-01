defmodule Ritmica.DataExchange.ImportExecution do
  @moduledoc false
  alias Ritmica.DataExchange.Record, as: ExchangeRecord
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Bookings, Customers, OrganizationJobs, Repo}
  alias Ritmica.DataExchange.Spreadsheet
  alias Ritmica.DataExchange.Policy

  def process(org, id) do
    loaded =
      OrganizationJobs.transaction(org, fn ->
        file = Repo.get_by(ExchangeRecord, id: id, organization_id: org, operation: :import)

        Ritmica.Reports.Relations.rows(
          List.wrap(file),
          :queued_imports,
          {:company, org},
          :exchange_file
        )

        {:ok, file}
      end)

    case loaded do
      {:ok, %{result: %{"status" => "pending"}} = file} ->
        if is_binary(file.content) and :crypto.hash(:sha256, file.content) == file.fingerprint do
          case Spreadsheet.read_rows(file.kind, file.content) do
            {:ok, rows} -> process_rows(file, rows)
            {:error, _} -> finish(file, "invalid_workbook")
          end
        else
          {:cancel, :stale_import}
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

      {:error, :stale_import} ->
        {:cancel, :stale_import}

      {:error, reason} when reason in [:forbidden, :not_found] ->
        {:cancel, :import_access_revoked}

      error ->
        OrganizationJobs.result(error)
    end
  end

  defp process_row(file, number, row) do
    result =
      with_current(file, fn current ->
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
        with_current(file, fn current ->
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
    with_current(file, fn file ->
      Repo.update(change(file, result: Map.put(file.result, "status", status), content: nil))
    end)
    |> case do
      {:error, :stale_import} -> {:cancel, :stale_import}
      result -> unwrap(result)
    end
  end

  defp with_current(file, fun) do
    Policy.authorize(file.actor_id, file.organization_id, file.branch_id, file.kind, fn _, _ ->
      case lock_file(file) do
        nil ->
          {:error, :stale_import}

        %{result: %{"status" => "pending"}} = current when current.content == file.content ->
          fun.(current)

        %{result: %{"status" => "pending"}} ->
          {:error, :stale_import}

        _ ->
          {:ok, nil}
      end
    end)
  end

  defp lock_file(file) do
    Repo.one(
      from(f in ExchangeRecord,
        where:
          f.id == ^file.id and f.organization_id == ^file.organization_id and
            f.actor_id == ^file.actor_id and f.branch_id == ^file.branch_id and
            f.kind == ^file.kind and
            f.operation == :import and f.fingerprint == ^file.fingerprint,
        lock: "FOR NO KEY UPDATE"
      )
    )
  end

  defp unwrap({:ok, _}), do: :ok
  defp unwrap(error), do: error

  defp apply_row(%{kind: :customers} = file, number, {:ok, [name, phone]}) do
    with {:ok, customer} <-
           Customers.create(
             file.actor_id,
             file.organization_id,
             file.branch_id,
             %{
               name: name,
               phone: phone
             },
             "xlsx-#{file.id}-#{number}"
           ) do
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
