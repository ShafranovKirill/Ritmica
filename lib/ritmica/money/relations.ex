defmodule Ritmica.Money.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        attempt: :bigint,
        benefit_type: :bigint,
        booking: :bigint,
        cash_entry: :bigint,
        certificate: :bigint,
        certificate_entry: :bigint,
        company: :bigint,
        decision: :bigint,
        location: :bigint,
        pass: :bigint,
        pass_entry: :bigint,
        performer: :bigint,
        policy: :bigint,
        receipt: :bigint,
        refund: :bigint,
        service: :bigint,
        share: :bigint,
        statement: :bigint
      },
      scopes: [:company],
      policies: [:money],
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
        question(:cash_entries, :location, :cash_entry, :grouped),
        question(:attempt_shares, :attempt, :share, :page),
        question(:allocated_bookings, :attempt, :booking, :page),
        question(:share_refunds, :share, :refund, :page),
        question(:share_receipts, :share, :receipt, :page),
        question(:share_decisions, :share, :decision, :page),
        question(:sale_receipts, :attempt, :receipt, :page),
        question(:visit_shares, :booking, :share, :page),
        question(:pass_candidates, :booking, :pass, :page),
        question(:certificate_candidates, :booking, :certificate, :page),
        question(:pass_history, :pass, :pass_entry, :page),
        question(:certificate_history, :certificate, :certificate_entry, :page),
        question(:pass_usage, :booking, :pass, :page),
        question(:certificate_credits, :booking, :certificate, :page),
        question(:payroll_statements, :location, :statement, :page),
        question(:performer_statements, :performer, :statement, :grouped),
        question(:eligible_services, :location, :service, :page),
        question(:dependent_services, :benefit_type, :location, :exists),
        question(:sale_types, :company, :benefit_type, :page),
        question(:managed_types, :company, :benefit_type, :page),
        question(:payment_policies, :company, :policy, :page)
      ]
    }
  end

  defp question(key, from, to, action) do
    lifecycle =
      cond do
        key == :dependent_services ->
          :complete

        key in [
          :sale_types,
          :managed_types,
          :pass_candidates,
          :certificate_candidates,
          :eligible_services,
          :payment_policies
        ] ->
          :current

        true ->
          :history
      end

    profile = %{
      consumer: key,
      limits: :owner,
      archive: lifecycle,
      denial_test: "test/payments/money_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: 1,
      from: from,
      to: to,
      scope: :company,
      policy: :money,
      lifecycle: lifecycle,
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
      definition: "lib/ritmica/money/relations.ex",
      operations: %{action => profile}
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    if Ritmica.RelationRead.enabled?(:m) do
      :ok =
        Ritmica.RelationRead.projected_rows(
          Ritmica.Money.RelationDirectory,
          {:money, name},
          source,
          type,
          rows,
          id
        )
    end

    rows
  end

  def blocked?(type, location, blocked) do
    if Ritmica.RelationRead.enabled?(:m) do
      :ok =
        Ritmica.RelationRead.exists(
          Ritmica.Money.RelationDirectory,
          %{key: {:money, :dependent_services}, scope: :company},
          {:benefit_type, type},
          {:location, location},
          blocked
        )
    end

    blocked
  end

  def cash(rows, branch) do
    if Ritmica.RelationRead.enabled?(:m) do
      :ok =
        Ritmica.RelationRead.grouped(
          Ritmica.Money.RelationDirectory,
          {:money, :cash_entries},
          {:location, branch},
          Enum.map(rows, &{:cash_entry, &1.id})
        )
    end

    rows
  end

  def dependencies(name, sources, type, targets) do
    if Ritmica.RelationRead.enabled?(:m) do
      groups =
        Map.new(sources, fn source ->
          {source, Enum.map(targets.(elem(source, 1)), &{type, &1})}
        end)

      :ok = Ritmica.RelationRead.groups(Ritmica.Money.RelationDirectory, {:money, name}, groups)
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

defmodule Ritmica.Money.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [money: Ritmica.Money.Relations],
    cursor: Ritmica.RelationCursor
end
