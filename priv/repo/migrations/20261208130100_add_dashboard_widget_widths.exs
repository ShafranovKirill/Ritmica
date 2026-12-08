defmodule Ritmica.Repo.Migrations.AddDashboardWidgetWidths do
  use Ecto.Migration

  def change do
    alter table(:dashboard_layouts) do
      add :compact_widgets, {:array, :string}, default: ["statuses", "shortcuts"], null: false
    end
  end
end
