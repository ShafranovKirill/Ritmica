defmodule Ritmica.Customers.Customer do
  use Ecto.Schema
  import Ecto.Changeset
  alias Ritmica.Customers.Phone

  schema "customers" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:account_id, :id)
    field(:name, :string)
    field(:category_id, :id)
    field(:stage, :string, default: "new")
    field(:contact_email, :string, redact: true)
    field(:phone, :string, redact: true)
    field(:phone_source, Ecto.Enum, values: [:manual, :verified], default: :manual)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(customer, attrs, fields) do
    customer
    |> cast(attrs, fields)
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :phone])
    |> validate_length(:name, max: 160)
    |> update_change(:contact_email, &String.trim/1)
    |> validate_length(:contact_email, max: 254)
    |> validate_format(:contact_email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/u)
    |> normalize_phone()
    |> foreign_key_constraint(:performer_id)
    |> foreign_key_constraint(:account_id)
    |> unique_constraint([:organization_id, :account_id])
  end

  defp normalize_phone(changeset) do
    case fetch_change(changeset, :phone) do
      {:ok, phone} ->
        case Phone.normalize(phone) do
          {:ok, normalized} ->
            put_change(changeset, :phone, normalized)

          {:error, :invalid_phone} ->
            add_error(changeset, :phone, "must be a valid contact number")
        end

      :error ->
        changeset
    end
  end
end
