defmodule Ritmica.DataExchange do
  @moduledoc "Branch-scoped XLSX exchange with restartable row results and audited downloads."
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Elixlsx.{Sheet, Workbook}
  alias Ritmica.{Access, Audit, Bookings, CRM, Customers, Repo}
  alias Ritmica.Scheduling.Journal
  alias XlsxReader.Cell

  @max_rows 1000
  @max_file 2_000_000
  @customer_columns ~w(name phone)
  @booking_columns ~w(customer_id service_id performer_id starts_at session_id)
  @kinds [:customers, :bookings]

  schema "data_exchange_files" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:actor_id, :id)
    field(:kind, Ecto.Enum, values: @kinds)
    field(:operation, Ecto.Enum, values: [:import, :export])
    field(:fingerprint, :binary, redact: true)
    field(:content, :binary, redact: true)
    field(:result, :map)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def permitted?(actor, org, branch, kind) when kind in @kinds,
    do: authorize(actor, org, branch, kind, fn _, _ -> {:ok, true} end) == {:ok, true}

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

  def import_result(actor, org, id) when is_integer(id) do
    with {:ok, %__MODULE__{operation: :import} = file} <- owned_file(actor, org, id) do
      authorize(actor, org, file.branch_id, file.kind, fn _, _ -> {:ok, file.result} end)
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  def import_result(actor, org, id, branch, kind) do
    with {:ok, %__MODULE__{operation: :import, branch_id: ^branch, kind: ^kind} = file} <-
           owned_file(actor, org, id) do
      authorize(actor, org, branch, kind, fn _, _ -> {:ok, file.result} end)
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  def prepare_export(actor, org, branch, kind) when kind in @kinds do
    authorize(actor, org, branch, kind, fn member, selected ->
      with {:ok, rows} <- export_rows(kind, member, selected.id),
           {:ok, bytes} <- workbook(kind, rows, :export),
           {:ok, file} <-
             Repo.insert(%__MODULE__{
               organization_id: org,
               branch_id: selected.id,
               actor_id: actor,
               kind: kind,
               operation: :export,
               content: bytes
             }),
           {:ok, _} <- Audit.record(actor, org, "xlsx.export_prepared", file.id) do
        {:ok, file.id}
      end
    end)
  end

  def download(actor, org, id) when is_integer(id) do
    with {:ok, %__MODULE__{operation: :export} = file} <- owned_file(actor, org, id) do
      authorize(actor, org, file.branch_id, file.kind, fn _, _ ->
        with {:ok, _} <- Audit.record(actor, org, "xlsx.export_downloaded", file.id) do
          {:ok,
           %{
             name: "#{file.kind}-#{file.id}.xlsx",
             mime_type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
             bytes: file.content
           }}
        end
      end)
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  defp owned_file(actor, org, id) when is_integer(actor) and is_integer(org) do
    Access.found(Repo.get_by(__MODULE__, organization_id: org, actor_id: actor, id: id))
  end

  defp owned_file(_, _, _), do: {:error, :forbidden}

  defp authorize(actor, org, branch, kind, fun) do
    Access.run(actor, org, :member, fn member ->
      with :ok <- CRM.staff_manager(member),
           true <- kind != :customers or Access.contacts?(member),
           {:ok, selected} <- Access.branch(member, branch) do
        fun.(member, selected)
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp get_or_create_import(actor, key, bytes) do
    case Repo.get_by(__MODULE__, key) do
      nil ->
        attrs =
          Map.new(key)
          |> Map.merge(%{
            actor_id: actor,
            content: bytes,
            result: %{"status" => "pending", "rows" => %{}},
            inserted_at: DateTime.utc_now()
          })

        case Repo.insert_all(__MODULE__, [attrs], on_conflict: :nothing, returning: true) do
          {1, [file]} ->
            with {:ok, _} <-
                   Audit.record(actor, file.organization_id, "xlsx.import_started", file.id),
                 do: {:ok, file}

          {0, _} ->
            {:ok, Repo.get_by!(__MODULE__, key)}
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
      else: Oban.insert(Ritmica.DataExchange.Worker.new(%{file_id: file.id}))
  end

  @doc false
  def process(id) do
    case Repo.get(__MODULE__, id) do
      %{operation: :import, result: %{"status" => "pending"}} = file ->
        case read_rows(file.kind, file.content) do
          {:ok, rows} -> process_rows(file, rows)
          {:error, _} -> finish(file, "invalid_workbook")
        end

      _ ->
        :ok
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
        error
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
    do: Repo.one!(from(f in __MODULE__, where: f.id == ^id, lock: "FOR NO KEY UPDATE"))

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

  defp read_rows(kind, bytes) do
    with true <- bounded_archive?(bytes),
         {:ok, package} <- XlsxReader.open(bytes, source: :binary),
         [sheet] <- XlsxReader.sheet_names(package),
         {:ok, [header | rows]} <-
           XlsxReader.sheet(package, sheet,
             cell_data_format: :cell,
             type_conversion: false,
             empty_rows: false
           ),
         true <-
           row_number(header) == 1 and
             cells(header, length(columns(kind))) == {:ok, columns(kind)},
         true <- length(rows) <= @max_rows do
      width = length(columns(kind))
      empty = {:ok, List.duplicate("", width)}

      parsed =
        for row <- rows,
            number = row_number(row),
            is_integer(number),
            values = cells(row, width),
            values != empty,
            do: {number, values}

      numbers = Enum.map(parsed, &elem(&1, 0))

      if Enum.uniq(numbers) == numbers and Enum.all?(numbers, &(&1 in 2..1_048_576)),
        do: {:ok, parsed},
        else: {:error, :invalid_workbook}
    else
      _ -> {:error, :invalid_workbook}
    end
  rescue
    _ -> {:error, :invalid_workbook}
  end

  defp bounded_archive?(bytes) do
    case :zip.list_dir(bytes) do
      {:ok, entries} when length(entries) <= 100 ->
        sizes = for {:zip_file, _, info, _, _, _} <- entries, do: elem(info, 1)
        Enum.sum(sizes) <= 8_000_000

      _ ->
        false
    end
  end

  defp row_number(row) do
    Enum.find_value(row, fn
      %Cell{ref: ref} when is_binary(ref) ->
        case Regex.run(~r/([0-9]+)\z/, ref, capture: :all_but_first) do
          [value] when byte_size(value) <= 7 -> String.to_integer(value)
          _ -> nil
        end

      _ ->
        nil
    end)
  end

  defp cells(row, width) when length(row) <= width do
    if Enum.all?(row, fn
         %Cell{formula: nil, value: v} -> is_binary(v) or is_number(v) or is_nil(v)
         "" -> true
         _ -> false
       end) do
      values =
        Enum.map(row, fn
          %Cell{value: value} -> to_string(value || "")
          "" -> ""
        end)

      {:ok, values ++ List.duplicate("", width - length(row))}
    else
      {:error, :invalid_cells}
    end
  end

  defp cells(_, _), do: {:error, :invalid_cells}

  defp columns(:customers), do: @customer_columns
  defp columns(:bookings), do: @booking_columns

  @doc false
  def workbook(kind, rows, mode \\ :import) do
    filename = "#{kind}.xlsx"

    header =
      if mode == :export and kind == :bookings,
        do: columns(kind) ++ ~w(booking_id status booking_starts_at_utc price_minor currency),
        else: columns(kind)

    sheet = %Sheet{name: "Ritmica", rows: [header | rows]}

    case Elixlsx.write_to_memory(%Workbook{sheets: [sheet]}, filename) do
      {:ok, {_, bytes}} -> {:ok, bytes}
      _ -> {:error, :xlsx_generation_failed}
    end
  end

  defp export_rows(:customers, member, branch) do
    Repo.all(
      from(c in Customers.scoped_customers(member),
        where: c.branch_id == ^branch,
        order_by: c.id,
        limit: @max_rows + 1,
        select: [c.name, c.phone]
      )
    )
    |> limit_export()
  end

  defp export_rows(:bookings, member, branch) do
    Repo.all(
      from([b, _] in Journal.scoped_bookings(member),
        where: b.branch_id == ^branch,
        order_by: [b.starts_at, b.id],
        limit: @max_rows + 1,
        select: b
      )
    )
    |> Enum.map(fn b ->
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
          b.currency
        ]
    end)
    |> limit_export()
  end

  defp limit_export(rows) when length(rows) <= @max_rows, do: {:ok, rows}
  defp limit_export(_), do: {:error, :export_too_large}

  defmodule Worker do
    use Oban.Worker, queue: :analytics, unique: [period: :infinity, states: :incomplete]

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"file_id" => id}}), do: Ritmica.DataExchange.process(id)
  end
end
