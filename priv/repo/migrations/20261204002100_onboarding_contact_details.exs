defmodule Ritmica.Repo.Migrations.OnboardingContactDetails do
  use Ecto.Migration

  def change do
    alter table(:onboarding_cards) do
      add :position, :string
      add :secondary_contact, :string
      add :preferred_channel, :string
    end
  end
end
