defmodule Ritmica.Campaigns.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        booking: :bigint,
        campaign: :bigint,
        company: :bigint,
        customer: :bigint,
        recipient: :bigint,
        segment: :bigint
      },
      scopes: [:company],
      policies: [:campaigns],
      lifecycles: [:current, :history, :complete],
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
        question(:dispatch_customers, :campaign, :customer, :complete),
        question(:live_audience, :segment, :customer, :current),
        question(:saved_audience, :campaign, :customer, :history),
        question(:campaign_recipients, :campaign, :recipient, :history),
        question(:locked_recipient, :company, :recipient, :history),
        question(:attributed_visits, :campaign, :booking, :history),
        question(:campaigns, :company, :campaign, :current),
        question(:campaign_rules, :company, :campaign, :current)
      ]
    }
  end

  defp question(key, from, to, lifecycle) do
    complete = lifecycle == :complete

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
      policy: :campaigns,
      lifecycle: lifecycle,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: unless(complete, do: :reference),
      ordering:
        if(complete,
          do: [{:target_id, :asc, :last}],
          else: [{:position, :asc, :last}, {:target_id, :asc, :last}]
        ),
      traversal: :live,
      definition: "lib/ritmica/campaigns/relations.ex",
      operations: if(complete, do: %{grouped: profile}, else: %{page: profile})
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    if Ritmica.RelationRead.enabled?(:g) do
      :ok =
        Ritmica.RelationRead.projected_rows(
          Ritmica.Campaigns.RelationDirectory,
          {:campaigns, name},
          source,
          type,
          rows,
          id
        )
    end

    rows
  end

  def dispatch_customers(campaign, audience, inserted) do
    if Ritmica.RelationRead.enabled?(:g) do
      expected = Enum.sort(for {customer, _} <- audience, do: {:customer, customer})
      actual = Enum.sort(for row <- inserted, do: {:customer, row.customer_id})

      if actual == expected do
        Ritmica.RelationRead.grouped(
          Ritmica.Campaigns.RelationDirectory,
          {:campaigns, :dispatch_customers},
          {:campaign, campaign},
          actual
        )
      else
        {:error, :audience_changed}
      end
    else
      :ok
    end
  end

  @impl true
  def load_set(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def load_set(_, _), do: {:error, :forbidden}

  @impl true
  def read(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def read(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Campaigns.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [campaigns: Ritmica.Campaigns.Relations],
    cursor: Ritmica.RelationCursor
end
