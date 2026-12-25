defmodule RitmicaWeb.OperationsLive.RegistryFilters do
  @moduledoc false

  alias RitmicaWeb.PeriodFilters

  @audit_fields ~w(from to actor action filter_branch subject_type subject sort size)
  @delivery_fields ~w(from to event channel status)

  def params(:audit, params),
    do: filters(params, @audit_fields ++ ~w(before record object_offset page_ref))

  def params(:notifications, params),
    do:
      filters(
        params,
        @delivery_fields ++ ~w(before_delivery before_wait record page_ref origin_rule)
      )

  def submitted(:audit, params) do
    params
    |> Map.put("filter_branch", params["branch"])
    |> present(@audit_fields)
    |> PeriodFilters.preserve_clear(params, "from", "to")
  end

  def submitted(:notifications, params),
    do: params |> present(@delivery_fields) |> PeriodFilters.preserve_clear(params, "from", "to")

  defp filters(params, keys) do
    params
    |> present(["all_dates" | keys])
    |> PeriodFilters.default("Etc/UTC", "from", "to")
  end

  defp present(params, keys) do
    params
    |> Map.take(keys)
    |> Map.filter(fn {key, value} ->
      limit = Map.get(%{"action" => 100, "page_ref" => 2500}, key, 640)

      is_binary(value) and byte_size(value) in 1..limit and String.valid?(value) and
        not String.contains?(value, <<0>>)
    end)
    |> Map.new(fn {key, value} -> {key, String.trim(value)} end)
    |> Map.reject(fn {_, value} -> value == "" end)
  end

  def period(raw) do
    %{}
    |> put_filter(:from, utc_date(raw["from"], 0))
    |> put_filter(:until, utc_date(raw["to"], 1))
  end

  defp utc_date(raw, offset) do
    case date(raw) do
      {:ok, date} -> DateTime.new!(Date.add(date, offset), ~T[00:00:00], "Etc/UTC")
      _ -> nil
    end
  end

  defp date(raw) when is_binary(raw) and byte_size(raw) == 10 do
    case Date.from_iso8601(raw) do
      {:ok, %{year: year}} = value when year in 1900..9998 -> value
      _ -> {:error, :invalid_date}
    end
  end

  defp date(_), do: {:error, :invalid_date}

  def time(value, zone),
    do: RitmicaWeb.Values.local(value, zone)

  defp put_filter(map, _, nil), do: map
  defp put_filter(map, key, value), do: Map.put(map, key, value)
end
