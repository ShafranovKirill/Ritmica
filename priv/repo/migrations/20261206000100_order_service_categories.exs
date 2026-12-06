defmodule Ritmica.Repo.Migrations.OrderServiceCategories do
  use Ecto.Migration

  def change do
    alter table(:service_categories) do
      add :position, :integer
    end
  end
end
