defmodule Ritmica.Catalog.Editor do
  @moduledoc "Category, service and price validation for unsaved catalog edits."
  alias Ritmica.Catalog.{Category, Offering, Service}

  def category_changeset(category, params),
    do: Category.changeset(category || %Category{}, params)

  def offering_changeset(params, minor),
    do: Offering.changeset(%Offering{}, Map.put(params, "price_minor", minor))

  def service_values(service) do
    Map.new(Map.from_struct(service || %Service{}), fn {key, value} ->
      {Atom.to_string(key), value}
    end)
  end

  def service_changeset(service, %{"category_id" => "new"} = params) do
    category = category_changeset(nil, %{name: params["category_name"]})
    changeset = Service.changeset(service || %Service{}, Map.delete(params, "category_id"))

    errors = Keyword.delete(changeset.errors, :category_id)
    changeset = %{changeset | errors: errors, valid?: errors == []}

    Enum.reduce(category.errors, changeset, fn {:name, {message, opts}}, acc ->
      Ecto.Changeset.add_error(acc, :category_name, message, opts)
    end)
  end

  def service_changeset(service, params), do: Service.changeset(service || %Service{}, params)
end
