defmodule Ritmica.Publication.DraftUpgrade do
  @moduledoc "Convert legacy form settings without reading published data."
  alias Ritmica.Publication.{BookingOptions, IndividualSettings}
  def convert(%{"form_type" => type} = content) when type in ~w(classic custom), do: content

  def convert(content) do
    case BookingOptions.kind(content) do
      "individual" ->
        Map.put(content, "form_type", "classic")

      kind ->
        layout = BookingOptions.settings(content)["group_layout"]

        conditional =
          BookingOptions.defaults()
          |> Map.put("kind", kind)
          |> Map.put("group_layout", layout)

        content
        |> Map.put("form_type", "custom")
        |> Map.put("conditional", conditional)
        |> Map.put("individual", individual(content))
    end
  end

  defp individual(content) do
    scenario = IndividualSettings.defaults()
    booking = get_in(content, ["blocks", "booking"]) || %{}

    scenario =
      if booking["specific"], do: Map.put(scenario, "performer_mode", "hide_any"), else: scenario

    case List.first(content["paths"] || []) do
      "free_order" ->
        scenario

      "performer_first" ->
        %{scenario | "format" => "steps", "order" => ~w(performer service time)}

      "time_first" ->
        %{scenario | "format" => "steps", "order" => ~w(time service performer)}

      "preselected" ->
        scenario = %{scenario | "format" => "steps"}

        Enum.reduce(~w(service performer), scenario, fn key, acc ->
          if id = booking[key <> "_id"] do
            acc |> Map.put(key <> "_mode", "suggest") |> Map.put(key <> "_id", id)
          else
            acc
          end
        end)

      _ ->
        %{scenario | "format" => "steps"}
    end
  end
end
