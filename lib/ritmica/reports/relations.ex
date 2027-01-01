defmodule Ritmica.Reports.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        account: :bigint,
        company: :bigint,
        exchange_file: :bigint,
        location: :bigint,
        report_file: :uuid,
        report_board: :uuid
      },
      scopes: [:company],
      policies: [:reports],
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
        question(:report_locations, :company, :location, :current),
        question(:nightly_locations, :company, :location, :current),
        question(:report_files, :account, :report_file, :history),
        question(:visible_boards, :account, :report_board, :current),
        question(:import_files, :account, :exchange_file, :history),
        question(:export_files, :account, :exchange_file, :history),
        question(:queued_imports, :company, :exchange_file, :history)
      ]
    }
    |> Ritmica.RelationRead.preloaded()
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  @impl true
  defdelegate projection_before?(key, left, right), to: Ritmica.RelationRead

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
      version: 2,
      from: from,
      to: to,
      scope: :company,
      policy: :reports,
      lifecycle: lifecycle,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: :reference,
      ordering: [{:position, :asc, :last}, {:target_id, :asc, :last}],
      traversal: :live,
      definition: "lib/ritmica/reports/relations.ex",
      operations: %{page: profile}
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    :ok =
      Ritmica.RelationRead.projected_rows(
        Ritmica.Reports.RelationDirectory,
        {:reports, name},
        source,
        type,
        rows,
        id
      )

    rows
  end

  @impl true
  def read(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Reports.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [reports: Ritmica.Reports.Relations],
    cursor: Ritmica.RelationCursor
end
