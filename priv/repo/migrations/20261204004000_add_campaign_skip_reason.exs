defmodule Ritmica.Repo.Migrations.AddCampaignSkipReason do
  use Ecto.Migration

  def change do
    alter table(:campaign_recipients) do
      add(:skip_reason, :text)
    end
  end
end
