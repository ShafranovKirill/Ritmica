defmodule Ritmica.Reports.Catalog do
  @moduledoc "Stable report numbers, titles and the business question each report answers."
  @source Path.expand("../../../priv/reports/catalog.json", __DIR__)
  @external_resource @source
  @cards @source |> File.read!() |> Jason.decode!(keys: :atoms)

  def get(number), do: Enum.find(@cards, &(&1.number == number))

  def search(query \\ "") when is_binary(query) do
    words = query |> String.downcase() |> String.split()

    Enum.filter(@cards, fn card ->
      text = String.downcase(Enum.join([card.name, card.question, card.group], " "))

      Enum.all?(words, fn word ->
        case Integer.parse(word) do
          {number, ""} -> card.number == number
          _ -> String.contains?(text, word)
        end
      end)
    end)
  end
end
