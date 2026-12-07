defmodule Ritmica.Catalog.Offering do
  use Ecto.Schema
  import Ecto.Changeset

  schema "offerings" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:service_id, :id)
    field(:duration_minutes, :integer)
    field(:price_minor, :integer)
    field(:inherits_price, :boolean, default: false)
    field(:currency, :string, default: "RUB")
    field(:public, :boolean, default: false)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(offering, attrs) do
    offering
    |> cast(attrs, [:price_minor, :currency, :public, :duration_minutes, :inherits_price])
    |> explicit_price(attrs)
    |> update_change(:currency, &String.upcase/1)
    |> validate_required([:price_minor, :currency, :public])
    |> validate_number(:price_minor,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 9_223_372_036_854_775_807
    )
    |> validate_number(:duration_minutes, greater_than: 0, less_than_or_equal_to: 2_147_483_647)
    |> validate_format(:currency, ~r/^[A-Z]{3}$/)
    |> foreign_key_constraint(:service_id)
    |> foreign_key_constraint(:performer_id)
  end

  # The existing branch editor and import API supply a concrete staff price.
  defp explicit_price(changeset, attrs) do
    if (Map.has_key?(attrs, :price_minor) or Map.has_key?(attrs, "price_minor")) and
         not (Map.has_key?(attrs, :inherits_price) or Map.has_key?(attrs, "inherits_price")) do
      put_change(changeset, :inherits_price, false)
    else
      changeset
    end
  end
end
