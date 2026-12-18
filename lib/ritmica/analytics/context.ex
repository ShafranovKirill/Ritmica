defmodule Ritmica.Analytics.Context do
  @moduledoc "Consent-bound public attribution. No database or provider access."
  @tags ~w(utm_source utm_medium utm_campaign utm_content utm_term)
  @max_id 9_223_372_036_854_775_807

  @doc false
  def public_context(%{"metrica_enabled" => false}, _, _), do: nil

  def public_context(content, attrs, flow_context) do
    answers = Map.get(attrs, "consents", %{})
    definition = Enum.find(content["consents"], &(&1["purpose"] == "analytics"))

    if definition && is_map(answers) do
      version = definition["version"]
      previous = if flow_context && flow_context["policy_version"] == version, do: flow_context

      case Map.fetch(answers, "analytics") do
        {:ok, true} ->
          context = previous || sanitize(attrs["attribution"])
          if context, do: Map.put(context, "policy_version", version)

        :error ->
          previous

        _ ->
          nil
      end
    end
  end

  defp sanitize(attrs) when is_map(attrs) do
    tags = Map.take(attrs, @tags) |> Map.filter(fn {_, value} -> safe_tag?(value) end)

    values =
      %{
        "campaign_ref" => numeric_id(attrs["campaign_id"]),
        "client_id" => visitor_id(attrs["ClientID"]),
        "yclid" => visitor_id(attrs["yclid"])
      }
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    if map_size(tags) + map_size(values) > 0, do: Map.put(values, "tags", tags)
  end

  defp sanitize(_), do: nil

  defp numeric_id(value) when is_integer(value) and value in 1..@max_id, do: value

  defp numeric_id(value) when is_binary(value) and byte_size(value) in 1..19 do
    case Integer.parse(value) do
      {number, ""} -> numeric_id(number)
      _ -> nil
    end
  end

  defp numeric_id(_), do: nil

  defp visitor_id(value) when is_binary(value) and byte_size(value) in 1..32 do
    if Regex.match?(~r/\A[0-9]+\z/, value), do: value
  end

  defp visitor_id(_), do: nil

  def safe_tag?(value) when is_binary(value) and byte_size(value) in 1..80,
    do: Regex.match?(~r/\A[A-Za-z0-9_.-]+\z/, value)

  def safe_tag?(_), do: false
end
