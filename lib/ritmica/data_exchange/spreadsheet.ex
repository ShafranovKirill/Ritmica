defmodule Ritmica.DataExchange.Spreadsheet do
  @moduledoc false
  alias Elixlsx.{Sheet, Workbook}
  alias XlsxReader.Cell

  @max_rows 1000
  @customer_columns ~w(name phone)
  @booking_columns ~w(customer_id service_id performer_id starts_at session_id)

  def read_rows(kind, bytes) do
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
        do:
          columns(kind) ++
            ~w(booking_id status booking_starts_at_utc price_minor currency) ++ ["Пространство"],
        else: columns(kind)

    write(filename, [header | rows])
  end

  def write(filename, rows) do
    sheet = %Sheet{name: "Ritmica", rows: rows}

    case Elixlsx.write_to_memory(%Workbook{sheets: [sheet]}, filename) do
      {:ok, {_, bytes}} -> {:ok, bytes}
      _ -> {:error, :xlsx_generation_failed}
    end
  end
end
