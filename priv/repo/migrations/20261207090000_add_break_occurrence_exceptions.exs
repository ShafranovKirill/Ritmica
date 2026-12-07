defmodule Ritmica.Repo.Migrations.AddBreakOccurrenceExceptions do
  use Ecto.Migration

  def up do
    alter table(:schedule_rules) do
      add :source_rule_id, references(:schedule_rules, on_delete: :delete_all)
    end

    create unique_index(:schedule_rules, [:source_rule_id, :day])
    drop constraint(:schedule_rules, :schedule_rule_shape)

    create constraint(:schedule_rules, :schedule_rule_shape,
             check: """
             num_nonnulls(day, weekday) = 1 AND (weekday IS NULL OR weekday BETWEEN 1 AND 7)
             AND ((kind IN ('shift', 'break') AND starts_at IS NOT NULL AND ends_at IS NOT NULL AND source_rule_id IS NULL)
               OR (kind = 'closed' AND starts_at IS NULL AND ends_at IS NULL AND source_rule_id IS NULL)
               OR (kind = 'skip_break' AND day IS NOT NULL AND starts_at IS NULL AND ends_at IS NULL AND source_rule_id IS NOT NULL))
             """
           )
  end

  def down do
    drop constraint(:schedule_rules, :schedule_rule_shape)
    execute "DELETE FROM schedule_rules WHERE kind = 'skip_break'"
    drop unique_index(:schedule_rules, [:source_rule_id, :day])

    alter table(:schedule_rules) do
      remove :source_rule_id
    end

    create constraint(:schedule_rules, :schedule_rule_shape,
             check: """
             num_nonnulls(day, weekday) = 1 AND (weekday IS NULL OR weekday BETWEEN 1 AND 7)
             AND ((kind IN ('shift', 'break') AND starts_at IS NOT NULL AND ends_at IS NOT NULL)
               OR (kind = 'closed' AND starts_at IS NULL AND ends_at IS NULL))
             """
           )
  end
end
