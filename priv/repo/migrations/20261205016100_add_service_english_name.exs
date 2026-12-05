defmodule Ritmica.Repo.Migrations.AddServiceEnglishName do
  use Ecto.Migration

  def change do
    alter table(:services) do
      add :public_name_en, :string, size: 160
    end
  end
end
