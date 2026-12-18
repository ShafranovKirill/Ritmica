defmodule Ritmica.Analytics.Yandex do
  @moduledoc false
  alias Ritmica.ProviderJSON, as: HTTP

  @direct "https://api.direct.yandex.com/json/v5"
  @metrica "https://api-metrika.yandex.net/management/v1/counter"
  @money_limit 9_223_372_036_854_775_807

  def upload(connection, conversion) do
    with {:ok, headers} <- headers(connection) do
      query = URI.encode_query(%{"comment" => conversion.comment, "type" => "BASIC"})
      boundary = "ritmica" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)

      body = """
      --#{boundary}\r
      Content-Disposition: form-data; name="file"; filename="conversion.csv"\r
      Content-Type: text/csv\r
      \r
      #{conversion.column},Target,DateTime\r
      #{conversion.visitor},#{conversion.goal},#{conversion.timestamp}\r
      --#{boundary}--\r
      """

      url = metrica(connection) <> "/upload?" <> query

      with {:ok, {200, _, raw}} <-
             Ritmica.ProviderTransport.raw_post(
               url,
               "multipart/form-data; boundary=" <> boundary,
               body,
               headers
             ),
           {:ok, %{"uploading" => %{"id" => id}}} when is_integer(id) <- Jason.decode(raw) do
        {:ok, id}
      else
        {:ok, {code, _, _}} when code in [400, 401, 403, 404, 422] -> {:error, :rejected}
        _ -> {:error, :unknown}
      end
    end
  end

  def find_upload(connection, comment) do
    with {:ok, headers} <- headers(connection),
         {:ok, %{"uploadings" => uploads}} when is_list(uploads) <-
           HTTP.get(metrica(connection) <> "/uploadings?limit=100", headers),
         %{"id" => id} when is_integer(id) <- Enum.find(uploads, &(&1["comment"] == comment)) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  def status(connection, id) do
    case headers(connection) do
      {:ok, headers} ->
        case HTTP.get(metrica(connection) <> "/uploading/" <> id, headers) do
          {:ok, %{"uploading" => %{"status" => "PROCESSED"}}} -> :processed
          {:ok, %{"uploading" => %{"status" => "LINKAGE_FAILURE"}}} -> :failed
          _ -> :pending
        end

      _ ->
        :pending
    end
  end

  def costs(connection, job) do
    with {:ok, headers} <- headers(connection) do
      headers =
        headers ++
          [
            {"Client-Login", connection.direct_login},
            {"processingMode", "auto"},
            {"returnMoneyInMicros", "false"},
            {"skipReportHeader", "true"},
            {"skipColumnHeader", "true"},
            {"skipReportSummary", "true"}
          ]

      report = %{
        "params" => %{
          "SelectionCriteria" => %{
            "DateFrom" => Date.to_iso8601(job.starts_on),
            "DateTo" => Date.to_iso8601(job.ends_on)
          },
          "FieldNames" => ~w(Date CampaignId Cost),
          "ReportName" => "Ritmica #{job.id}",
          "ReportType" => "CAMPAIGN_PERFORMANCE_REPORT",
          "DateRangeType" => "CUSTOM_DATE",
          "Format" => "TSV",
          "IncludeVAT" => if(connection.include_vat, do: "YES", else: "NO"),
          "IncludeDiscount" => "YES"
        }
      }

      url = @direct <> "/reports"
      body = Jason.encode!(report)
      options = [max_bytes: 2_000_000]

      case Ritmica.ProviderTransport.raw_post(
             url,
             "application/json; charset=utf-8",
             body,
             headers,
             options
           ) do
        {:ok, {200, _, body}} ->
          with {:ok, rows} <- parse_costs(body),
               {:ok, names} <- campaign_names(rows, headers) do
            {:ok, Enum.map(rows, &Map.put(&1, :campaign_name, names[&1.campaign_ref]))}
          end

        {:ok, {status, reply_headers, _}} when status in [201, 202] ->
          {:pending, retry_in(reply_headers)}

        {:ok, {status, _, _}} when status in [400, 401, 403, 404, 422] ->
          {:error, :rejected}

        _ ->
          {:error, :provider_unavailable}
      end
    end
  end

  @doc false
  def parse_costs(body) do
    if String.valid?(body) do
      body
      |> String.trim_leading("\uFEFF")
      |> String.split(~r/\r?\n/, trim: true)
      |> Enum.reduce_while({:ok, []}, fn line, {:ok, acc} ->
        case String.split(line, "\t") do
          [date, campaign, cost] ->
            with {:ok, day} <- Date.from_iso8601(date),
                 {id, ""} when id in 1..@money_limit <- Integer.parse(campaign),
                 {:ok, amount} <- minor(cost) do
              {:cont, {:ok, [%{day: day, campaign_ref: id, amount_minor: amount} | acc]}}
            else
              _ -> {:halt, {:error, :invalid_report}}
            end

          _ ->
            {:halt, {:error, :invalid_report}}
        end
      end)
    else
      {:error, :invalid_report}
    end
  end

  defp minor(value) do
    if byte_size(value) <= 22 and Regex.match?(~r/\A[0-9]+(\.[0-9]{1,2})?\z/, value) do
      amount = value |> Decimal.new() |> Decimal.mult(100) |> Decimal.to_integer()
      if amount <= @money_limit, do: {:ok, amount}, else: {:error, :invalid_report}
    else
      {:error, :invalid_report}
    end
  end

  defp campaign_names(rows, headers) do
    rows
    |> Enum.map(& &1.campaign_ref)
    |> Enum.uniq()
    |> Enum.chunk_every(100)
    |> Enum.reduce_while({:ok, %{}}, fn ids, {:ok, acc} ->
      request = %{
        "method" => "get",
        "params" => %{
          "SelectionCriteria" => %{"Ids" => ids},
          "FieldNames" => ~w(Id Name)
        }
      }

      case HTTP.post_json(@direct <> "/campaigns", request, headers) do
        {:ok, %{"result" => %{"Campaigns" => campaigns}}} when is_list(campaigns) ->
          names = for %{"Id" => id, "Name" => name} <- campaigns, into: %{}, do: {id, name}
          {:cont, {:ok, Map.merge(acc, names)}}

        _ ->
          {:halt, {:error, :provider_unavailable}}
      end
    end)
  end

  defp retry_in(headers) do
    case Enum.find_value(headers, fn {key, value} ->
           if String.downcase(to_string(key)) == "retryin", do: to_string(value)
         end) do
      nil ->
        60

      value ->
        case Integer.parse(value) do
          {seconds, ""} when seconds > 0 -> seconds
          _ -> 60
        end
    end
  end

  defp metrica(connection), do: "#{@metrica}/#{connection.counter_id}/offline_conversions"

  defp headers(connection) do
    case System.get_env("RITMICA_YANDEX_#{connection.organization_id}_#{connection.secret_ref}") do
      token when is_binary(token) and byte_size(token) > 0 ->
        {:ok, [{"Authorization", "Bearer " <> token}]}

      _ ->
        {:error, :not_configured}
    end
  end
end
