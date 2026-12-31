defmodule Ritmica.CRM.Category do
  use Ecto.Schema

  import Ecto.Changeset

  schema "customer_categories" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:description, :string)
  end

  def changeset(record, attrs) do
    record
    |> Ritmica.TextValidation.cast_text(attrs, [:name, :description],
      name: 100,
      description: 1000
    )
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
    |> update_change(:description, &Ritmica.TextValidation.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 100)
    |> validate_length(:description, max: 1000)
    |> unique_constraint(:name, name: :customer_categories_organization_id_name_index)
  end
end

defmodule Ritmica.CRM.Segment do
  use Ecto.Schema

  import Ecto.Changeset

  schema "customer_segments" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:description, :string)
    field(:criteria, :map)
    field(:enabled, :boolean, default: true)
    field(:calculated_at, :utc_datetime_usec)
    field(:snapshot_revision, Ecto.UUID, read_after_writes: true)
  end

  def changeset(record, attrs) do
    record
    |> Ritmica.TextValidation.cast_text(attrs, [:name, :description, :criteria],
      name: 100,
      description: 1000
    )
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
    |> update_change(:description, &Ritmica.TextValidation.trim/1)
    |> validate_required([:name, :criteria])
    |> validate_length(:name, max: 100)
    |> validate_length(:description, max: 1000)
    |> unique_constraint(:name, name: :customer_segments_organization_id_name_index)
  end
end

defmodule Ritmica.CRM.Discount do
  use Ecto.Schema

  schema "customer_discounts" do
    field(:organization_id, :id)
    field(:customer_id, :id)
    field(:service_id, :id)
    field(:name, :string)
    field(:priority, :integer)
    field(:combinable, :boolean)
    field(:percent, :integer)
    field(:revision, :integer)
  end
end

defmodule Ritmica.CRM.BonusEntry do
  use Ecto.Schema

  schema "customer_bonus_entries" do
    field(:organization_id, :id)
    field(:booking_id, :id)
    field(:customer_id, :id)
    field(:actor_id, :id)
    field(:points, :integer)
    field(:reason, :string)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule Ritmica.Campaigns.Campaign do
  use Ecto.Schema

  schema "campaigns" do
    field(:organization_id, :id)
    field(:request_key, :string, redact: true)
    field(:scenario, :string)
    field(:rule_id, :id)
    field(:run_on, :date)
    field(:active, :boolean, default: false)
    field(:criteria, :map, redact: true)
    field(:segment_id, :id)
    field(:actor_id, :id)
    field(:channel, Ecto.Enum, values: [:push, :sms])
    field(:body, :string, redact: true)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

defmodule Ritmica.Campaigns.Recipient do
  use Ecto.Schema

  schema "campaign_recipients" do
    field(:organization_id, :id)
    field(:campaign_id, :id)
    field(:customer_id, :id)

    field(:status, Ecto.Enum,
      values: [:pending, :sending, :accepted, :delivered, :failed, :skipped, :unknown]
    )

    field(:provider_id, :string)
    field(:skip_reason, :string)
    timestamps(type: :utc_datetime_usec)
  end
end
