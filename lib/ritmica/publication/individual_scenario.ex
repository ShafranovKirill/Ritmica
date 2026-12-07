defmodule Ritmica.Publication.IndividualScenario do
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

  def release_error,
    do:
      gettext(
        "Проверьте фиксированный предвыбор, категории и целевые ссылки. Для каждого ограничения нужно доступное предложение."
      )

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

  def any_exclusions(scenario, branch) do
    (scenario["excluded_any_ids"] || []) ++
      (get_in(scenario, ["excluded_any_by_branch", to_string(branch)]) || [])
  end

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

  def locations(content, offers) do
    scenario = active(content) || %{}
    keys = Enum.map(offers, &to_string(&1.branch.id))
    Map.take(scenario["branch_locations"] || %{}, keys)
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

  def scope_link(content, key) do
    case get_in(active(content) || %{}, ["links", key]) do
      nil -> {:error, :not_found}
      link -> {:ok, Map.merge(content, %{"target_link" => link, "target_key" => key})}
    end
  end

  def public_content(content) do
    content = Map.drop(content, ~w(target_link target_key))

    case active(content) do
      nil ->
        Map.delete(content, "individual")

      scenario ->
        Map.put(
          content,
          "individual",
          Map.drop(scenario, ~w(links category_ids service_id performer_id branch_locations))
        )
    end
  end

  def campaign(content, attrs) do
    case {get_in(content, ["target_link", "campaign"]), attrs["attribution"]} do
      {campaign, attribution}
      when is_binary(campaign) and (is_nil(attribution) or is_map(attribution)) ->
        default = Map.get(attribution || %{}, "utm_campaign")

        if is_binary(default) and Regex.match?(~r/\A[A-Za-z0-9_.-]{1,80}\z/, default) do
          attrs
        else
          Map.put(attrs, "attribution", Map.put(attribution || %{}, "utm_campaign", campaign))
        end

      _ ->
        attrs
    end
  end

  def locked(content) do
    scenario = active(content) || %{}
    from_form = pinned(scenario, ["fixed"])

    case content["target_link"] do
      %{"mode" => "fixed"} = link -> Map.merge(Map.take(link, @ids), from_form)
      _ -> from_form
    end
  end

  def preselection(content, raw) do
    scenario = active(content) || %{}

    pinned(scenario, ~w(suggest))
    |> Map.merge(Map.take(content["target_link"] || %{}, @ids))
    |> Map.merge(raw)
    |> Map.merge(locked(content))
  end

  defp pinned(scenario, modes) do
    for key <- ~w(service performer),
        scenario[key <> "_mode"] in modes,
        id = scenario[key <> "_id"],
        is_integer(id),
        into: %{},
        do: {key <> "_id", id}
  end

  def allows?(content, offer) do
    case active(content) do
      nil ->
        true

      scenario ->
        allowed_lock?(locked(content), offer) and
          (scenario["category_ids"] == [] or
             get_in(offer, [:category, :id]) in scenario["category_ids"])
    end
  end

  defp allowed_lock?(settings, offer) do
    Enum.all?(settings, fn {key, id} ->
      case key do
        "branch_id" -> offer.branch.id == id
        "service_id" -> offer.service.id == id
        "performer_id" -> offer.performer.id == id
      end
    end)
  end

  def release(content, offers) do
    case active(content) do
      nil ->
        :ok

      scenario ->
        preset = pinned(scenario, ~w(suggest fixed))

        if missing_pin?(scenario) or
             (map_size(preset) > 0 and not Enum.any?(offers, &allowed_lock?(preset, &1))) or
             (scenario["category_ids"] != [] and offers == []) or
             (scenario["performer_mode"] == "auto_any" and offers != [] and
                Enum.all?(offers, &(&1.performer.id in any_exclusions(scenario, &1.branch.id)))) or
             Enum.any?(scenario["links"], fn {_, link} ->
               target = Map.merge(preset, Map.take(link, @ids))
               not Enum.any?(offers, &allowed_lock?(target, &1))
             end),
           do: {:error, :invalid_individual_selection},
           else: :ok
    end
  end

  defp missing_pin?(scenario) do
    Enum.any?(~w(service performer), fn key ->
      scenario[key <> "_mode"] in ~w(suggest fixed) and is_nil(scenario[key <> "_id"])
    end)
  end
end
