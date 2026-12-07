defmodule Ritmica.Repo.Migrations.EncryptStoreCredentials do
  use Ecto.Migration

  def change do
    alter table(:payment_stores) do
      modify :secret_ref, :text, null: true, from: {:text, null: false}
      add :encrypted_key, :binary
    end

    create constraint(:payment_stores, :payment_store_credential,
             check: "num_nonnulls(secret_ref, encrypted_key) = 1"
           )
  end
end
