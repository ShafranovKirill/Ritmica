defmodule Ritmica.Repo.Migrations.AddServicePhotos do
  use Ecto.Migration

  def change do
    alter table(:services) do
      add :photo_data, :text
    end
  end
end
