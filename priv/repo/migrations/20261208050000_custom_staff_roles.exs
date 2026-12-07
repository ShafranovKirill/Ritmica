defmodule Ritmica.Repo.Migrations.CustomStaffRoles do
  use Ecto.Migration

  def up do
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

  def down do
    # Dropping a profile in use would silently grant its base role's permissions.
    execute("LOCK TABLE memberships, invitations IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$ BEGIN
      IF EXISTS (SELECT 1 FROM memberships WHERE custom_role IS NOT NULL)
        OR EXISTS (SELECT 1 FROM invitations WHERE custom_role IS NOT NULL) THEN
        RAISE EXCEPTION 'Cannot remove custom roles while a membership or invitation references one';
      END IF;
    END $$
    """)

    for table_name <- [:invitations, :memberships] do
      drop constraint(table_name, :valid_custom_role)
      alter table(table_name), do: remove(:custom_role)
    end
  end
end
