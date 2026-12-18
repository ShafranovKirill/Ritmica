defmodule Ritmica.Publication.IndividualSettings do
  use Gettext, backend: Ritmica.Gettext
  @moduledoc false

  @steps ~w(service performer time)
  @labels %{
    "service" => gettext_noop("Выберите услугу"),
    "performer" => gettext_noop("Выберите специалиста"),
    "time" => gettext_noop("Выберите дату и время")
  }
  @ids ~w(branch_id service_id performer_id)

  def steps, do: @steps

  def labels, do: @labels

  def step_label(key), do: Gettext.gettext(Ritmica.Gettext, Map.fetch!(@labels, key))

  def defaults do
    %{
      "format" => "menu",
      "order" => @steps,
      "labels" => @labels,
      "service_mode" => "choose",
      "performer_mode" => "show_any",
      "category_ids" => [],
      "branch_view" => "list",
      "branch_locations" => %{},
      "excluded_any_ids" => [],
      "excluded_any_by_branch" => %{},
      "nearby" => true,
      "performer_caption" => "specialization",
      "links" => %{}
    }
  end

  def active(%{"form_type" => "custom", "individual" => %{} = scenario}), do: scenario
  def active(_), do: nil

  def valid?(nil), do: true

  def valid?(%{} = scenario) do
    with %{
           "format" => format,
           "order" => order,
           "labels" => labels,
           "service_mode" => service_mode,
           "performer_mode" => performer_mode,
           "category_ids" => categories,
           "excluded_any_ids" => excluded,
           "nearby" => nearby,
           "performer_caption" => caption,
           "links" => links
         } <- scenario do
      Map.keys(scenario) -- (Map.keys(defaults()) ++ ~w(service_id performer_id)) == [] and
        format in ~w(menu steps short) and is_list(order) and
        Enum.sort(order) == Enum.sort(@steps) and
        is_map(labels) and Enum.sort(Map.keys(labels)) == Enum.sort(@steps) and
        Enum.all?(Map.values(labels), &label?/1) and
        service_mode in ~w(choose suggest fixed) and
        performer_mode in ~w(show_any hide_any auto_any suggest fixed) and
        optional_id?(scenario["service_id"]) and optional_id?(scenario["performer_id"]) and
        ids?(categories) and ids?(excluded) and
        valid_branch_exclusions?(Map.get(scenario, "excluded_any_by_branch", %{})) and
        is_boolean(nearby) and caption in ~w(specialization position) and
        valid_locations?(scenario) and valid_links?(links)
    else
      _ -> false
    end
  end

  def valid?(_), do: false

  defp label?(label) do
    is_binary(label) and byte_size(label) <= 320 and String.valid?(label) and
      String.length(String.trim(label)) in 1..80
  end

  defp optional_id?(nil), do: true
  defp optional_id?(id), do: id?(id)
  defp id?(id), do: is_integer(id) and id in 1..9_223_372_036_854_775_807
  defp ids?(ids), do: is_list(ids) and Enum.all?(ids, &id?/1) and Enum.uniq(ids) == ids

  defp valid_branch_exclusions?(branches) when is_map(branches) do
    Enum.all?(branches, fn {branch, ids} ->
      case is_binary(branch) && Integer.parse(branch) do
        {id, ""} -> id?(id) and ids?(ids)
        _ -> false
      end
    end)
  end

  defp valid_branch_exclusions?(_), do: false

  defp valid_locations?(scenario) do
    locations = Map.get(scenario, "branch_locations", %{})

    Map.get(scenario, "branch_view", "list") in ~w(list map) and is_map(locations) and
      Enum.all?(locations, fn
        {id, %{"lat" => lat, "lon" => lon}} when is_binary(id) ->
          case Integer.parse(id) do
            {id, ""} ->
              id?(id) and is_number(lat) and lat >= -85 and lat <= 85 and
                is_number(lon) and lon >= -180 and lon <= 180

            _ ->
              false
          end

        _ ->
          false
      end)
  end

  defp valid_links?(links) when is_map(links) and map_size(links) <= 30 do
    Enum.all?(links, fn {key, link} ->
      is_binary(key) and Regex.match?(~r/\A[a-z0-9][a-z0-9-]{0,62}\z/, key) and
        is_map(link) and link["mode"] in ~w(suggest fixed) and
        Map.keys(link) -- (["mode", "campaign"] ++ @ids) == [] and
        (is_nil(link["campaign"]) or label?(link["campaign"])) and
        map_size(Map.take(link, @ids)) > 0 and
        Enum.all?(Map.take(link, @ids), fn {_, id} -> id?(id) end)
    end)
  end

  defp valid_links?(_), do: false
end
