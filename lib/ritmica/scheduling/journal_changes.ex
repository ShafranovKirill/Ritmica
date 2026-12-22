defmodule Ritmica.Scheduling.JournalChanges do
  @moduledoc "Transactional journal notifications for changes to visit facts."
  # PostgreSQL delivers these signals only after the enclosing transaction commits.
  def notify(spans, kind) when kind in [:occupancy, :status] do
    # A performer may be listed in another branch of the same organization.
    for {org, changes} <- Enum.group_by(spans, & &1.organization_id),
        batch <- Enum.chunk_every(changes, 48) do
      # Absolute half-open spans allow each receiving location to use its own local day.
      areas =
        for span <- batch do
          [
            Map.get(span, :branch_id),
            span.performer_id,
            DateTime.to_unix(span.starts_at, :microsecond),
            DateTime.to_unix(span.ends_at, :microsecond)
          ]
        end

      Oban.Notifier.notify(:journal_schedule, %{
        org: org,
        kind: Atom.to_string(kind),
        areas: Enum.uniq(areas)
      })
    end

    :ok
  end
end
