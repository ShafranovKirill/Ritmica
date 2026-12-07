defmodule Ritmica.Repo.Migrations.AllowServicesWithoutCategory do
  use Ecto.Migration

  def change do
    execute(
      "ALTER TABLE services ALTER COLUMN category_id DROP NOT NULL",
      "ALTER TABLE services ALTER COLUMN category_id SET NOT NULL"
    )
  end
end
