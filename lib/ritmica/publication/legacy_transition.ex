defmodule Ritmica.Publication.LegacyTransition do
  @moduledoc false

  alias Ritmica.Publication.{ConditionalPaths, IndividualScenario, PublishedForm}

  def convert(%{"form_type" => type} = content) when type in ~w(classic custom), do: content

  def convert(content) do
    case ConditionalPaths.kind(content) do
      "individual" ->
        Map.put(content, "form_type", "classic")

      kind ->
        layout = ConditionalPaths.settings(content)["group_layout"]

        conditional =
          ConditionalPaths.defaults()
          |> Map.put("kind", kind)
          |> Map.put("group_layout", layout)

        content
        |> Map.put("form_type", "custom")
        |> Map.put("conditional", conditional)
        |> Map.put("individual", individual(content))
    end
  end

  defp individual(content) do
    scenario = IndividualScenario.defaults()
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

  def compare(org, catalog, old, target) do
    before = PublishedForm.catalog_for_content(org.id, catalog, old).offerings
    after_conversion = PublishedForm.catalog_for_content(org.id, catalog, target).offerings
    missing = MapSet.difference(MapSet.new(before), MapSet.new(after_conversion))
    added = MapSet.difference(MapSet.new(after_conversion), MapSet.new(before))
    kind = ConditionalPaths.kind(target)

    []
    |> check(MapSet.size(missing) > 0, {:missing_offers, keys(missing)})
    |> check(MapSet.size(added) > 0, {:added_offers, keys(added)})
    |> check(
      kind in ~w(group mixed) and
        ConditionalPaths.booking_branches(org, target, after_conversion) == [],
      :no_group_offers
    )
    |> check(
      kind in ~w(individual mixed) and Enum.all?(after_conversion, &group?/1),
      :no_individual_offers
    )
  end

  defp keys(offers) do
    offers
    |> Enum.map(&{&1.branch.id, &1.service.id, &1.performer.id})
    |> Enum.sort()
  end

  defp group?(offer), do: offer.service.service_type == "group"
  defp check(errors, true, error), do: errors ++ [error]
  defp check(errors, false, _), do: errors

  def previous_api?(content),
    do: content["legacy_booking_api"] == true and is_nil(content["target_key"])

  def same_api?(active, draft), do: api_terms(active) == api_terms(draft)

  defp api_terms(content) do
    settings = ConditionalPaths.settings(content)

    individual =
      Map.merge(IndividualScenario.defaults(), IndividualScenario.active(content) || %{})

    booking = get_in(content, ["blocks", "booking"]) || %{}

    {
      Map.take(
        content,
        ~w(form_type fields consents contact_required telegram email_login vk call sms)
      ),
      Enum.sort(content["branch_ids"] || []),
      Enum.sort(content["origins"] || []),
      Map.drop(settings, ~w(group_layout)),
      Map.take(
        individual,
        ~w(service_mode service_id performer_mode performer_id category_ids excluded_any_ids excluded_any_by_branch)
      )
      |> Map.reject(fn {_, value} -> is_nil(value) end),
      Map.reject(booking, fn {_, value} -> value in [nil, false] end)
    }
  end
end
