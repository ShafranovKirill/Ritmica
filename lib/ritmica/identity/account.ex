defmodule Ritmica.Identity.Account do
  use Ecto.Schema
  import Ecto.Changeset

  @schema_prefix "public"
  schema "accounts" do
    field(:name, :string)
    field(:operator, :boolean, default: false)
    field(:client_session_version, :integer, default: 0, redact: true)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(account, attrs) do
    account
    |> cast(attrs, [:name])
    |> update_change(:name, fn
      nil -> nil
      name -> String.trim(name)
    end)
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
  end
end
