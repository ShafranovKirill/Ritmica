defmodule Ritmica.Publication.IndividualScenario do
  @moduledoc false
  @ids ~w(branch_id service_id performer_id)
  defdelegate release_error(), to: Ritmica.Publication.PathMessages
  alias Ritmica.Publication.IndividualSettings
  defdelegate defaults(), to: IndividualSettings
  defdelegate labels(), to: IndividualSettings
  defdelegate valid?(settings), to: IndividualSettings
  defdelegate active(content), to: IndividualSettings

  def any_exclusions(scenario, branch) do
    (scenario["excluded_any_ids"] || []) ++
      (get_in(scenario, ["excluded_any_by_branch", to_string(branch)]) || [])
  end

  def locations(content, offers) do
    scenario = active(content) || %{}
    keys = Enum.map(offers, &to_string(&1.branch.id))
    Map.take(scenario["branch_locations"] || %{}, keys)
  end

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
