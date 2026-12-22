defmodule Ritmica.Repo.Migrations.IntegrationsAndRequisites do
  use Ecto.Migration

  def change do
    counterparty_requisites()
    add_platform_integration_checks()
  end

  defp counterparty_requisites do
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

  defp add_platform_integration_checks do
    alter table(:platform_integrations) do
      add :settings_revision, :uuid, null: false, default: fragment("gen_random_uuid()")
      add :check_status, :string
      add :checked_at, :utc_datetime_usec
    end
  end
end
