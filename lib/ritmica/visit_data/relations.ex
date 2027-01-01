defmodule Ritmica.VisitData.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        booking: :bigint,
        company: :bigint,
        location: :bigint,
        occupancy: :bigint,
        performer: :bigint,
        rule: :bigint,
        window: :bigint
      },
      scopes: [:company],
      policies: [:visit_data],
      lifecycles: [:current],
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
        question(:schedule_rules, :performer, :rule, :grouped),
        question(:schedule_windows, :performer, :window, :grouped),
        question(:busy_performers, :company, :performer, :page),
        question(:benefit_locations, :booking, :location, :grouped),
        question(:receipt_visits, :company, :booking, :page),
        question(:payment_visits, :company, :booking, :page),
        question(:reserved_time, :performer, :occupancy, :page)
      ]
    }
  end

  defp question(key, from, to, action) do
    profile = %{
      consumer: key,
      limits: :owner,
      archive: :current,
      denial_test: "test/scheduling/visit_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: 1,
      from: from,
      to: to,
      scope: :company,
      policy: :visit_data,
      lifecycle: :current,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: if(action == :page, do: :reference),
      ordering:
        if(action == :page,
          do: [{:position, :asc, :last}, {:target_id, :asc, :last}],
          else: [{:target_id, :asc, :last}]
        ),
      traversal: :live,
      definition: "lib/ritmica/visit_data/relations.ex",
      operations: %{action => profile}
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    if Ritmica.RelationRead.enabled?(:v) do
      :ok =
        Ritmica.RelationRead.projected_rows(
          Ritmica.VisitData.RelationDirectory,
          {:visit_data, name},
          source,
          type,
          rows,
          id
        )
    end

    rows
  end

  def dependencies(name, sources, type, targets) do
    if Ritmica.RelationRead.enabled?(:v) do
      groups =
        Map.new(sources, fn source ->
          {source, Enum.map(targets.(elem(source, 1)), &{type, &1})}
        end)

      :ok =
        Ritmica.RelationRead.groups(
          Ritmica.VisitData.RelationDirectory,
          {:visit_data, name},
          groups
        )
    end

    :ok
  end

  @impl true
  def read(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def read(_, _), do: {:error, :forbidden}

  @impl true
  def load_set(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def load_set(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.VisitData.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [visit_data: Ritmica.VisitData.Relations],
    cursor: Ritmica.RelationCursor
end
