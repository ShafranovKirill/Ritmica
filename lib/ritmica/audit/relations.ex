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
        question(:organization_events, :company, :audit_event, :history),
        question(:audit_events, :company, :audit_event, :history),
        question(:visit_events, :company, :event, :history)
      ]
    }
    |> Ritmica.RelationRead.preloaded()
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  @impl true
  defdelegate projection_before?(key, left, right), to: Ritmica.RelationRead

  defp question(key, from, to, lifecycle) do
    all = key == :organization_events

    profile = %{
      consumer: key,
      limits: :owner,
      archive: lifecycle,
      denial_test: "test/growth/service_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: if(all, do: 1, else: 2),
      from: from,
      to: to,
      scope: :company,
      policy: :audit,
      lifecycle: lifecycle,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: unless(all, do: :reference),
      ordering:
        if(all,
          do: [{:target_id, :asc, :last}],
          else: [{:position, :asc, :last}, {:target_id, :asc, :last}]
        ),
      traversal: :live,
      definition: "lib/ritmica/audit/relations.ex",
      operations: if(all, do: %{grouped: profile}, else: %{page: profile})
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    :ok =
      Ritmica.RelationRead.projected_rows(
        Ritmica.Audit.RelationDirectory,
        {:audit, name},
        source,
        type,
        rows,
        id
      )

    rows
  end

  # list_for_organization already returns all IDs in ascending order.
  def organization_events(events, org) do
    :ok =
      Ritmica.RelationRead.grouped(
        Ritmica.Audit.RelationDirectory,
        {:audit, :organization_events},
        {:company, org},
        Enum.map(events, &{:audit_event, &1.id})
      )

    events
  end

  @impl true
  def load_set(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def load_set(_, _), do: {:error, :forbidden}

  @impl true
  def read(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Audit.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [audit: Ritmica.Audit.Relations],
    cursor: Ritmica.RelationCursor
end
