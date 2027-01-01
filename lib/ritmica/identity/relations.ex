defmodule Ritmica.Identity.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        company: :bigint,
        membership: :bigint,
        invitation: :bigint,
        location: :bigint,
        account: :bigint,
        customer: :bigint
      },
      scopes: [:company],
      policies: [:identity],
      lifecycles: [:current],
      projections: %{
        reference: %{position: :integer},
        grant: %{position: :integer, all_branches: :boolean}
      },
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
        question(:owned_companies, :account, :company, :grouped),
        question(:affected_accounts, :company, :account, :grouped),
        question(:company_memberships, :company, :membership, :page),
        question(:team_members, :company, :membership, :page),
        question(:team_invitations, :company, :invitation, :page),
        question(:member_grants, :membership, :location, :grouped),
        question(:invite_grants, :invitation, :location, :grouped),
        question(:active_member, :account, :company, :exists),
        question(:account_customer, :account, :customer, :page),
        question(:requested_locations, :company, :location, :count)
      ]
    }
    |> Ritmica.RelationRead.preloaded()
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  @impl true
  defdelegate projection_before?(key, left, right), to: Ritmica.RelationRead

  defp question(key, from, to, action) do
    profile = %{
      consumer: key,
      limits: :owner,
      archive: :current,
      denial_test: "test/foundation/people_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: if(action == :grouped, do: 1, else: 2),
      from: from,
      to: to,
      scope: :company,
      policy: :identity,
      lifecycle: :current,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection:
        cond do
          action != :page -> nil
          to in [:membership, :invitation] -> :grant
          true -> :reference
        end,
      ordering:
        if(action == :page,
          do: [{:position, :asc, :last}, {:target_id, :asc, :last}],
          else: [{:target_id, :asc, :last}]
        ),
      traversal: :live,
      definition: "lib/ritmica/identity/relations.ex",
      operations: %{action => profile}
    }
  end

  @impl true
  def read(_, _), do: {:error, :forbidden}

  @impl true
  def load_set(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def load_set(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Identity.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [identity: Ritmica.Identity.Relations],
    cursor: Ritmica.RelationCursor
end
