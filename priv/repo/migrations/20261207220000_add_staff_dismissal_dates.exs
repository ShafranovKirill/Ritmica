defmodule Ritmica.Repo.Migrations.AddStaffDismissalDates do
  use Ecto.Migration

  def change do
    alter table(:performers), do: add(:dismissed_at, :utc_datetime_usec)
    alter table(:memberships), do: add(:dismissed_at, :utc_datetime_usec)
  end
end
