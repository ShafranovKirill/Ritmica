defmodule Ritmica.Repo.Migrations.CounterpartyRequisites do
  use Ecto.Migration

  def change do
    alter table(:counterparties, prefix: "public") do
      modify :country, :text, default: "Россия", from: {:text, default: nil}

      for field <- [
            :registration_address,
            :ogrnip,
            :ogrn,
            :kpp,
            :tax_regime,
            :vat_mode,
            :bank_name,
            :bank_bik,
            :settlement_account,
            :correspondent_account
          ],
          do: add(field, :text)
    end
  end
end
