defmodule Ritmica.Delivery.ProviderKey do
  @moduledoc false
  @behaviour Relix.Relations.Codec
  @impl true
  def normalize(key) when is_binary(key) and byte_size(key) in 1..255 do
    if String.valid?(key), do: {:ok, key}, else: :error
  end

  def normalize(_), do: :error
end

defmodule Ritmica.Delivery.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        account: :bigint,
        integration: Ritmica.Delivery.ProviderKey,
        booking: :bigint,
        company: :bigint,
        connection: :bigint,
        conversion_delivery: :bigint,
        cost_import: :bigint,
        customer: :bigint,
        delivery: :bigint,
        event: :bigint,
        notification_rule: :bigint
      },
      scopes: [:company, :platform],
      policies: [:delivery],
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
        question(:operator_integrations, :account, :integration, :current),
        question(:notification_rules, :company, :notification_rule, :current),
        question(:deliveries, :company, :delivery, :history),
        question(:delivery_booking, :delivery, :booking, :current),
        question(:delivery_rule, :delivery, :notification_rule, :current),
        question(:delivery_event, :delivery, :event, :history),
        question(:connections, :company, :connection, :current),
        question(:connection_deliveries, :connection, :conversion_delivery, :history),
        question(:connection_imports, :connection, :cost_import, :history),
        question(:conversion_events, :connection, :event, :history),
        question(:email_recipient, :company, :customer, :current)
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
      scope: if(key == :operator_integrations, do: :platform, else: :company),
      policy: :delivery,
      lifecycle: lifecycle,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: :reference,
      ordering: [{:position, :asc, :last}, {:target_id, :asc, :last}],
      traversal: :live,
      definition: "lib/ritmica/delivery/relations.ex",
      operations: %{page: profile}
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    if name == :operator_integrations do
      :ok =
        Ritmica.RelationRead.sequence(
          Ritmica.Delivery.RelationDirectory,
          %{key: {:delivery, name}, scope: :platform},
          source,
          rows,
          fn row, index ->
            %{target: {:integration, id.(row)}, fields: %{position: index}}
          end
        )
    else
      :ok =
        Ritmica.RelationRead.projected_rows(
          Ritmica.Delivery.RelationDirectory,
          {:delivery, name},
          source,
          type,
          rows,
          id
        )
    end

    rows
  end

  @impl true
  def read(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Delivery.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [delivery: Ritmica.Delivery.Relations],
    cursor: Ritmica.RelationCursor
end
