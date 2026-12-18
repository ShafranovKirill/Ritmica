defmodule Ritmica.Catalog.PublicOffers do
  @moduledoc "Summaries and details restricted to the offerings of the resolved form."
  import Ecto.Query
  alias Ritmica.Repo

  def compact_catalog(catalog) do
    offers = catalog.offerings

    %{
      slug: catalog.slug,
      name: catalog.name,
      branches: catalog_entities(offers, :branch),
      categories: catalog_entities(offers, :category),
      services:
        catalog_entities(offers, :service)
        |> Enum.map(&Map.drop(&1, [:gallery, :public_description, :public_description_html])),
      performers:
        catalog_entities(offers, :performer) |> Enum.map(&Map.delete(&1, :public_description)),
      offers:
        Enum.map(offers, fn offer ->
          [
            offer.branch.id,
            get_in(offer, [:category, :id]),
            offer.service.id,
            offer.performer.id,
            offer.duration_minutes,
            offer.price_minor,
            offer.currency,
            Map.get(offer, :inherits_price, false)
          ]
        end)
    }
  end

  def catalog_detail(catalog, type, id, branch) do
    field = if type == "service", do: :service, else: :performer

    result =
      Enum.find_value(catalog.offerings, fn offer ->
        item = Map.fetch!(offer, field)
        if item.id == id and offer.branch.id == branch, do: item
      end)

    cond do
      field == :service && result ->
        photo =
          Repo.one(
            from(s in Ritmica.Catalog.Service, where: s.id == ^result.id, select: s.photo_data)
          )

        {:ok,
         result
         |> Map.drop([:public_description_html])
         |> Map.merge(%{
           photo_data: photo,
           description_html:
             Ritmica.Catalog.StaffDescription.html(
               result[:public_description_html] || result.public_description
             )
         })}

      field == :performer && result ->
        {:ok,
         Map.put(
           result,
           :description_html,
           Ritmica.Catalog.StaffDescription.html(result.public_description)
         )}

      true ->
        Ritmica.Access.found(result)
    end
  end

  defp catalog_entities(offers, key) do
    offers |> Enum.map(&Map.fetch!(&1, key)) |> Enum.reject(&is_nil/1) |> Enum.uniq_by(& &1.id)
  end
end
