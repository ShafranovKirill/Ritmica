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
          for offer <- catalog.offerings,
              branch?(content, offer.branch.id),
              IndividualScenario.allows?(content, offer) do
            if content["address_visible"] == false or not has_address?(offer.branch),
              do: hide_address(offer),
              else: offer
          end
    }
  end

  def hide_address(%{branch: branch} = offer) do
    translations =
      Map.new(branch[:translations] || %{}, fn {lang, text} ->
        {lang, Map.drop(text, ~w(address landmarks directions))}
      end)

    %{
      offer
      | branch:
          Map.merge(branch, %{
            address: nil,
            landmarks: nil,
            directions: nil,
            map_url: nil,
            map_point: nil,
            has_map_preview: false,
            translations: translations,
            media: Enum.reject(branch[:media] || [], &(&1["purpose"] == "directions"))
          })
    }
  end

  def has_address?(%{address: address}) when is_binary(address), do: String.trim(address) != ""
  def has_address?(_), do: false

  defdelegate branch?(content, id), to: Ritmica.Access.Forms
end
