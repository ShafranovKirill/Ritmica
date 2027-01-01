defmodule Ritmica.DataExchange do
  @moduledoc "Branch-scoped XLSX exchange with restartable row results and audited downloads."
  alias Ritmica.DataExchange.Record, as: ExchangeRecord
  import Ecto.Query

  alias Ritmica.{Access, Audit, Customers, OrganizationStorage, Repo}
  alias Ritmica.DataExchange.{Import, ImportExecution, Spreadsheet}
  alias Ritmica.VisitFacts
  alias Ritmica.DataExchange.Space
  alias Ritmica.DataExchange.Policy

  @max_rows 1000
  @kinds ExchangeRecord.kinds()

  def visible?(member, kind) when kind in [:visits, :customers] do
    Ritmica.Permissions.available?(member, :exchange) and
      Policy.authorize_kind(member, kind) == :ok and
      (kind != :customers or Ritmica.Permissions.available?(member, :customers))
  end

  def permitted?(actor, org, branch, kind) when kind in @kinds,
    do: Policy.authorize(actor, org, branch, kind, fn _, _ -> {:ok, true} end) == {:ok, true}

  defdelegate import_file(actor, org, branch, kind, bytes), to: Import
  defdelegate process(org, id), to: ImportExecution
  defdelegate workbook(kind, rows, mode \\ :import), to: Spreadsheet

  def import_result(actor, org, id) when is_integer(id) do
    with {:ok, %ExchangeRecord{operation: :import} = file} <- owned_file(actor, org, id) do
      Policy.authorize(actor, org, file.branch_id, file.kind, fn _, _ ->
        import_data(file, actor)
      end)
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  def import_result(actor, org, id, branch, kind) do
    with {:ok, %ExchangeRecord{operation: :import, branch_id: ^branch, kind: ^kind} = file} <-
           owned_file(actor, org, id) do
      Policy.authorize(actor, org, branch, kind, fn _, _ -> import_data(file, actor) end)
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  defp import_data(file, actor) do
    Ritmica.Reports.Relations.rows([file], :import_files, {:account, actor}, :exchange_file)
    {:ok, file.result}
  end

  def prepare_export(actor, org, branch, kind) when kind in @kinds do
    Ritmica.Access.for_account(actor, org, :exchange, fn context, member ->
      opts = [prefix: OrganizationStorage.prefix(context)]

      with :ok <- Policy.authorize_kind(member, kind),
           {:ok, selected} <- Access.branch(member, branch, opts),
           {:ok, rows} <- export_rows(kind, member, selected.id, opts),
           {:ok, bytes} <- Spreadsheet.workbook(kind, rows, :export),
           {:ok, file} <-
             Repo.insert(
               %ExchangeRecord{
                 organization_id: org,
                 branch_id: selected.id,
                 actor_id: actor,
                 kind: kind,
                 operation: :export,
                 content: bytes
               },
               opts
             ),
           {:ok, _} <- Audit.record(actor, org, "xlsx.export_prepared", file.id, nil, nil, opts) do
        {:ok, file.id}
      end
    end)
  end

  def download(actor, org, id) when is_integer(id) do
    Ritmica.Access.for_account(actor, org, :exchange, fn context, member ->
      opts = [prefix: OrganizationStorage.prefix(context)]

      with %ExchangeRecord{} = file <-
             Repo.get_by(
               ExchangeRecord,
               [organization_id: org, actor_id: actor, id: id, operation: :export],
               opts
             ),
           :ok <- Policy.authorize_kind(member, file.kind),
           {:ok, _} <- Access.branch(member, file.branch_id, opts),
           [_] <-
             Ritmica.Reports.Relations.rows(
               [file],
               :export_files,
               {:account, actor},
               :exchange_file
             ),
           {:ok, _} <- Audit.record(actor, org, "xlsx.export_downloaded", file.id, nil, nil, opts) do
        {:ok,
         %{
           name: "#{file.kind}-#{file.id}.xlsx",
           mime_type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
           bytes: file.content
         }}
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp owned_file(actor, org, id) when is_integer(actor) and is_integer(org) do
    Ritmica.Access.for_account(actor, org, :exchange, fn context, _ ->
      Access.found(
        Repo.get_by(ExchangeRecord, [organization_id: org, actor_id: actor, id: id],
          prefix: OrganizationStorage.prefix(context)
        )
      )
    end)
  end

  defp owned_file(_, _, _), do: {:error, :forbidden}

  defp export_rows(:customers, member, branch, opts) do
    Repo.all(
      from(c in Customers.scoped_customers(member),
        where: c.branch_id == ^branch,
        order_by: c.id,
        limit: @max_rows + 1,
        select: [c.name, c.phone]
      ),
      opts
    )
    |> limit_export()
  end

  defp export_rows(:bookings, member, branch, opts) do
    Repo.all(
      from([b, session] in VisitFacts.scoped_bookings(member),
        left_join: space in Space,
        on:
          space.id == coalesce(session.space_id, b.space_id) and
            space.branch_id == b.branch_id and space.organization_id == b.organization_id,
        where: b.branch_id == ^branch,
        order_by: [b.starts_at, b.id],
        limit: @max_rows + 1,
        select: {b, space.name}
      ),
      opts
    )
    |> Enum.map(fn {b, space} ->
      if b.session_id do
        [to_string(b.customer_id), "", "", "", to_string(b.session_id)]
      else
        [
          to_string(b.customer_id),
          to_string(b.service_id),
          to_string(b.performer_id),
          DateTime.to_iso8601(b.starts_at),
          ""
        ]
      end ++
        [
          to_string(b.id),
          Atom.to_string(b.status),
          DateTime.to_iso8601(b.starts_at),
          to_string(b.price_minor),
          b.currency,
          space || "Не указано"
        ]
    end)
    |> limit_export()
  end

  defp limit_export(rows) when length(rows) <= @max_rows, do: {:ok, rows}
  defp limit_export(_), do: {:error, :export_too_large}
end
