defmodule Ritmica.Repo.Migrations.DocumentAccessScopes do
  use Ecto.Migration

  def change do
    execute(
      "COMMENT ON COLUMN accounts.operator IS 'Администратор Ritmica: служебные полномочия платформы. Доступ в рабочий кабинет определяется отдельным членством в организации.'",
      "COMMENT ON COLUMN accounts.operator IS NULL"
    )

    execute(
      "COMMENT ON COLUMN memberships.role IS 'Базовая роль внутри organization_id: owner — владелец организации, admin — управляющий, performer — сотрудник. Профиль или пользовательская роль уточняют права. Служебный доступ определяется accounts.operator.'",
      "COMMENT ON COLUMN memberships.role IS NULL"
    )
  end
end
