defmodule Ritmica.DataExchange.Import do
  @moduledoc false
  alias Ritmica.DataExchange.Record, as: ExchangeRecord

  alias Ritmica.{Audit, OrganizationJobs, Repo}
  alias Ritmica.DataExchange.Worker
  import Ritmica.DataExchange.Policy, only: [authorize: 5]

  @max_file 2_000_000
  @kinds ExchangeRecord.kinds()

  def import_file(actor, org, branch, kind, bytes)
      when kind in @kinds and is_binary(bytes) and byte_size(bytes) in 1..@max_file do
    authorize(actor, org, branch, kind, fn _, selected ->
      hash = :crypto.hash(:sha256, bytes)

      key = [
        organization_id: org,
        branch_id: selected.id,
        kind: kind,
        operation: :import,
        fingerprint: hash
      ]

      with {:ok, file} <- get_or_create_import(actor, key, bytes),
           {:ok, file} <- ensure_import_access(file, actor),
           {:ok, _} <- enqueue(file) do
        {:ok, file.id}
      end
    end)
  end

  def import_file(_, _, _, _, _), do: {:error, :invalid_workbook}

  defp get_or_create_import(actor, key, bytes) do
    case Repo.get_by(ExchangeRecord, key) do
      nil ->
        attrs =
          Map.new(key)
          |> Map.merge(%{
            actor_id: actor,
            content: bytes,
            result: %{"status" => "pending", "rows" => %{}},
            inserted_at: DateTime.utc_now()
          })

        case Repo.insert_all(ExchangeRecord, [attrs], on_conflict: :nothing, returning: true) do
          {1, [file]} ->
            with {:ok, _} <-
                   Audit.record(actor, file.organization_id, "xlsx.import_started", file.id),
                 do: {:ok, file}

          {0, _} ->
            {:ok, Repo.get_by!(ExchangeRecord, key)}
        end

      file ->
        {:ok, file}
    end
  end

  defp ensure_import_access(%{actor_id: actor} = file, actor), do: {:ok, file}
  defp ensure_import_access(_, _), do: {:error, :already_imported}

  defp enqueue(file) do
    if file.result["status"] in ["complete", "invalid_workbook"],
      do: {:ok, nil},
      else:
        Oban.insert(Worker.new(OrganizationJobs.args(file.organization_id, :file_id, file.id)))
  end
end
