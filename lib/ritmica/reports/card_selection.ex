defmodule Ritmica.Reports.CardSelection do
  @moduledoc "Add a report only once, including cards currently hidden on a board."
  alias Ritmica.Reports.Catalog

  def add(cards, n) do
    if Catalog.get(n) && !Enum.any?(cards, &(&1["number"] == n)),
      do: {:ok, cards ++ [%{"number" => n, "width" => "full", "hidden" => false}]},
      else: :error
  end

  def available(query, cards) do
    chosen = MapSet.new(cards, & &1["number"])

    for card <- Catalog.search(query),
        not MapSet.member?(chosen, card.number),
        do: {card.name, card.number}
  end

  def card(number), do: Catalog.get(number)
end
