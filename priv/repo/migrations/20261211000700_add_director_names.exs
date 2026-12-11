defmodule Ritmica.Repo.Migrations.AddDirectorNames do
  use Ecto.Migration

  def change do
    alter table(:organization_profiles, prefix: "public") do
      add :director_last_name, :text
      add :director_first_name, :text
      add :director_patronymic, :text
    end
  end
end
