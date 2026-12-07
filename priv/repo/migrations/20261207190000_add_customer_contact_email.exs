defmodule Ritmica.Repo.Migrations.AddCustomerContactEmail do
  use Ecto.Migration

  def change do
    alter table(:customers) do
      add :contact_email, :string
    end
  end
end
