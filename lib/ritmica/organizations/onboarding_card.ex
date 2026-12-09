defmodule Ritmica.Organizations.OnboardingCard do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:organization_id, :id, autogenerate: false}
  @schema_prefix "public"
  schema "onboarding_cards" do
    field(:contact_name, :string, redact: true)
    field(:phone, :string, redact: true)
    field(:email, :string, redact: true)
    field(:position, :string)
    field(:secondary_contact, :string, redact: true)
    field(:preferred_channel, :string)
    field(:internal_note, :string, redact: true)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(card, attrs) do
    card
    |> cast(attrs, [
      :contact_name,
      :phone,
      :email,
      :internal_note,
      :position,
      :secondary_contact,
      :preferred_channel
    ])
    |> validate_required(:contact_name)
    |> validate_length(:contact_name, max: 160)
    |> Ritmica.Customers.Phone.normalize_change()
    |> validate_length(:email, max: 255)
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+$/)
    |> validate_length(:internal_note, max: 5_000)
    |> validate_length(:position, max: 160)
    |> validate_length(:secondary_contact, max: 255)
    |> validate_inclusion(:preferred_channel, ~w(email phone))
    |> validate_contact()
  end

  defp validate_contact(changeset) do
    if get_field(changeset, :phone) || get_field(changeset, :email) do
      changeset
    else
      add_error(changeset, :phone, "provide a phone number or email")
    end
  end
end
