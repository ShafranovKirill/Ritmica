defmodule Ritmica.Organizations.Rename do
  @moduledoc "Apply the same company name rules to edits and compensation."
  import Ecto.Changeset

  def name_changeset(org, attrs) do
    org
    |> cast(attrs, [:name])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> Ritmica.BookingText.cast(attrs, name: 160)
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
  end
end
