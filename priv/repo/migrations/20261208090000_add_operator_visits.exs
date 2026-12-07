defmodule Ritmica.Repo.Migrations.AddOperatorVisits do
  use Ecto.Migration

  def change do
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
