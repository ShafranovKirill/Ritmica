defmodule Ritmica.Repo.Migrations.CounterpartyAccountLifecycle do
  use Ecto.Migration

  def change do
    alter table(:organization_profiles) do
      modify :counterparty_id,
             references(:counterparties, column: :account_id, on_delete: :nilify_all),
             from: references(:counterparties, column: :account_id)
    end

    alter table(:counterparties) do
      modify :account_id, references(:accounts, on_delete: :delete_all),
        from: references(:accounts)
    end
  end
end
