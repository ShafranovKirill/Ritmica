defmodule Ritmica.Audit.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        audit_event: :bigint,
        company: :bigint,
        event: :bigint
      },
      scopes: [:company],
      policies: [:audit],
      lifecycles: [:current, :history],
      projections: %{reference: %{position: :integer}},
      filters: %{},
      limits: %{
        owner: %{
          page_default: 30,
          page_max: 100,
          sources_max: 100,
          group_default: 20,
          group_max: 20,
          items_max: 2000,
          string_bytes: 4096,
          token_bytes: 8192
        }
      },
      questions: [
        question(:audit_events, :company, :audit_event, :history),
        question(:visit_events, :company, :event, :history)
      ]
    }
  end

  defp question(key, from, to, lifecycle) do
    profile = %{
      consumer: key,
      limits: :owner,
      archive: lifecycle,
      denial_test: "test/growth/service_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: 1,
      from: from,
      to: to,
      scope: :company,
      policy: :audit,
      lifecycle: lifecycle,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: :reference,
      ordering: [{:position, :asc, :last}, {:target_id, :asc, :last}],
      traversal: :live,
      definition: "lib/ritmica/audit/relations.ex",
      operations: %{page: profile}
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    if Ritmica.RelationRead.enabled?(:g) do
      :ok =
        Ritmica.RelationRead.projected_rows(
          Ritmica.Audit.RelationDirectory,
          {:audit, name},
          source,
          type,
          rows,
          id
        )
    end

    rows
  end

  @impl true
  def read(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def read(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Audit.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [audit: Ritmica.Audit.Relations],
    cursor: Ritmica.RelationCursor
end
