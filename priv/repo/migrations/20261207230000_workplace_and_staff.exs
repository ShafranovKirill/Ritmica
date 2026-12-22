defmodule Ritmica.Repo.Migrations.WorkplaceAndStaff do
  use Ecto.Migration

  def up do
    workplace_login()
    admin_permissions()
    add_workplace_passwords()
    add_initial_staff_password()
    add_workplace_recovery_phone()
    add_role_policies()
    staff_role_profiles()
    add_staff_thumbnails()
    add_staff_dismissal_dates()
    create_staff_personnel()
    custom_staff_roles()
    document_access_scopes()
    add_operator_visits()
  end

  defp workplace_login do
    create table(:workplace_credentials, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :address, :text, null: false
    end

    create unique_index(:workplace_credentials, [:address])

    create table(:workplace_challenges, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all)
      add :address_key, :binary, null: false
      add :ip_key, :binary, null: false
      add :browser_key, :binary, null: false
      add :digest, :binary, null: false
      add :purpose, :string, null: false
      add :tries, :integer, null: false, default: 0
      add :used_at, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:workplace_challenges, [:address_key, :inserted_at])
    create index(:workplace_challenges, [:ip_key, :inserted_at])

    create table(:workplace_sessions, primary_key: false) do
      add :digest, :binary, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :purpose, :string, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
    end

    create index(:workplace_sessions, [:account_id])
  end

  defp admin_permissions do
    alter table(:memberships) do
      add :cancel_in_bulk, :boolean, null: false, default: false
    end

    create constraint(:memberships, :bulk_cancellation_for_admins,
             check: "NOT cancel_in_bulk OR role = 'admin'"
           )
  end

  defp add_workplace_passwords do
    alter table(:workplace_credentials) do
      add :password_hash, :binary
      add :password_failures, :integer, default: 0, null: false
      add :last_failure, :utc_datetime_usec
    end
  end

  defp add_initial_staff_password do
    alter table(:workplace_credentials) do
      add :offer_password_change, :boolean, null: false, default: false
      add :provisioning_org_id, references(:organizations)
    end
  end

  defp add_workplace_recovery_phone do
    alter table(:workplace_credentials) do
      add :verified_recovery_phone, :string
    end

    create unique_index(:workplace_credentials, [:verified_recovery_phone])
  end

  defp add_role_policies do
    alter table(:organizations) do
      add :role_policies, :map, null: false, default: %{}
    end

    for source <- [:memberships, :invitations] do
      alter table(source) do
        add :all_branches, :boolean, null: false, default: false
      end
    end
  end

  defp staff_role_profiles do
    for table_name <- [:memberships, :invitations] do
      alter table(table_name) do
        add :role_profile, :string
      end

      create constraint(table_name, :valid_role_profile,
               check: "role_profile IS NULL OR (role = 'admin' AND role_profile = 'reception')"
             )
    end
  end

  defp add_staff_thumbnails do
    alter table(:performers), do: add(:thumbnail_data, :text)
  end

  defp add_staff_dismissal_dates do
    alter table(:performers), do: add(:dismissed_at, :utc_datetime_usec)
    alter table(:memberships), do: add(:dismissed_at, :utc_datetime_usec)
  end

  defp create_staff_personnel do
    create table(:staff_personnel) do
      add :organization_id, references(:organizations), null: false
      add :performer_id, references(:performers, with: [organization_id: :organization_id])
      add :membership_id, references(:memberships, with: [organization_id: :organization_id])
      add :first_name, :string
      add :last_name, :string
      add :middle_name, :string
      add :hired_on, :date
      add :permit_expires_on, :date
      add :phone, :string
      add :citizenship, :string
      add :gender, :string, null: false, default: "unknown"
      add :passport, :text
      add :tax_id, :string
      add :insurance_number, :string
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:staff_personnel, :one_staff_target,
             check: "num_nonnulls(performer_id, membership_id) = 1"
           )

    create unique_index(:staff_personnel, [:organization_id, :performer_id])
    create unique_index(:staff_personnel, [:organization_id, :membership_id])
  end

  defp custom_staff_roles do
    for table_name <- [:memberships, :invitations] do
      alter table(table_name) do
        add :custom_role, :string
      end

      create constraint(table_name, :valid_custom_role,
               check:
                 "custom_role IS NULL OR (role IN ('admin', 'performer') AND role_profile IS NULL AND custom_role LIKE 'custom-%')"
             )
    end
  end

  defp document_access_scopes do
    execute(
      "COMMENT ON COLUMN accounts.operator IS 'Администратор Ritmica: служебные полномочия платформы. Доступ в рабочий кабинет определяется отдельным членством в организации.'",
      "COMMENT ON COLUMN accounts.operator IS NULL"
    )

    execute(
      "COMMENT ON COLUMN memberships.role IS 'Базовая роль внутри organization_id: owner — владелец организации, admin — управляющий, performer — сотрудник. Профиль или пользовательская роль уточняют права. Служебный доступ определяется accounts.operator.'",
      "COMMENT ON COLUMN memberships.role IS NULL"
    )
  end

  defp add_operator_visits do
    alter table(:workplace_sessions) do
      add :operator_digest,
          references(:workplace_sessions, column: :digest, type: :binary, on_delete: :delete_all)

      add :organization_id, references(:organizations, on_delete: :delete_all)
    end

    create unique_index(:workplace_sessions, [:account_id],
             where: "operator_digest IS NOT NULL",
             name: :workplace_visit_actor
           )
  end
end
