defmodule Ritmica.Publication.BookingOptions do
  @moduledoc "Form options and offer selection, independent of availability and payment checks."
  alias Ritmica.Publication.{IndividualScenario, FormOrigin}

  @defaults %{
    "kind" => "individual",
    "group_layout" => "list",
    "show_phone" => false,
    "max_seats" => 1,
    "max_dates" => 1,
    "pass_mode" => "standard",
    "pass_shop_url" => nil
  }

  def defaults, do: @defaults
  def settings(content), do: Map.merge(@defaults, content["conditional"] || %{})

  def valid?(nil), do: true

  def valid?(%{} = settings) do
    Map.keys(settings) -- Map.keys(@defaults) == [] and
      settings["kind"] in ~w(individual group mixed) and
      settings["group_layout"] in ~w(list week) and
      Map.get(settings, "show_phone", false) in [true, false] and
      is_integer(settings["max_dates"]) and settings["max_dates"] in 1..10 and
      is_integer(settings["max_seats"]) and settings["max_seats"] in 1..100 and
      settings["pass_mode"] in ~w(standard optional required) and
      valid_shop_url?(settings["pass_shop_url"])
  end

  def valid?(_), do: false

  defp valid_shop_url?(nil), do: true

  defp valid_shop_url?(url) when is_binary(url) and byte_size(url) <= 500,
    do:
      String.valid?(url) and FormOrigin.safe_url?(url) and
        not is_nil(FormOrigin.origin_of(url))

  defp valid_shop_url?(_), do: false

  def kind(%{"form_type" => "classic"}), do: "individual"
  def kind(%{"form_type" => "custom"} = content), do: settings(content)["kind"]

  def kind(content) do
    case content["paths"] do
      ["group_schedule" | _] -> "group"
      paths -> if "group_schedule" in paths, do: "mixed", else: "individual"
    end
  end

  def group?(content), do: kind(content) in ~w(group mixed)
  def individual?(content), do: kind(content) in ~w(individual mixed)

  def pass_mode(%{"form_type" => "custom"} = content), do: settings(content)["pass_mode"]
  def pass_mode(_), do: "standard"

  def group_offers(content, offers, branch) do
    Enum.filter(offers, &(&1.branch.id == branch and IndividualScenario.allows?(content, &1)))
  end

  defdelegate allows?(content, offer), to: IndividualScenario
  defdelegate any_exclusions(scenario, branch), to: IndividualScenario

  def previous_api?(content),
    do: content["legacy_booking_api"] == true and is_nil(content["target_key"])

  def limit_catalog(catalog, content) do
    %{
      catalog
      | offerings:
          Enum.filter(catalog.offerings, fn offer ->
            branch?(content, offer.branch.id) and IndividualScenario.allows?(content, offer)
          end)
    }
  end

  def branch?(%{"branch_ids" => [_ | _] = ids}, id), do: id in ids
  def branch?(_, _), do: true
end
