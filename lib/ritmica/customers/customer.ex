defmodule Ritmica.Customers.Customer do
  use Ecto.Schema
  import Ecto.Changeset
  alias Ritmica.Phone

  schema "customers" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:person_id, :id, read_after_writes: true)
    field(:performer_id, :id)
    field(:account_id, :id)
    field(:name, :string)
    field(:category_id, :id)
    field(:tags, {:array, :string}, load_in_query: false)
    field(:birth_date, :date, redact: true)
    field(:lifecycle, :map, virtual: true)
    field(:stage, :string, default: "new")
    field(:contact_email, :string, redact: true)
    field(:phone, :string, redact: true)
    field(:phone_source, Ecto.Enum, values: [:manual, :verified], default: :manual)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(customer, attrs, fields) do
    customer
    |> Ritmica.TextValidation.cast_text(attrs, fields, name: 160, contact_email: 254)
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
    |> Phone.normalize_change()
    |> validate_required([:name])
    |> validate_change(:birth_date, fn field, day ->
      if Date.after?(day, Date.utc_today()), do: [{field, "is invalid"}], else: []
    end)
    |> validate_length(:name, max: 160)
    |> update_change(:contact_email, &Ritmica.TextValidation.trim/1)
    |> validate_length(:contact_email, max: 254)
    |> validate_format(:contact_email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/u)
    |> foreign_key_constraint(:performer_id)
    |> foreign_key_constraint(:account_id)
    |> unique_constraint([:organization_id, :account_id])
  end
end
