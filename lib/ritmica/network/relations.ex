defmodule Ritmica.Network.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        attempt: :bigint,
        audit_event: :bigint,
        booking: :bigint,
        campaign: :bigint,
        certificate: :bigint,
        company: :bigint,
        connection: :bigint,
        customer: :bigint,
        delivery: :bigint,
        exchange_file: :bigint,
        invitation: :bigint,
        pass: :bigint,
        receipt: :bigint,
        segment: :bigint,
        statement: :bigint,
        wait_entry: :bigint
      },
      scopes: [:company],
      policies: [:network],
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
        question(:records, :company, :booking, :current),
        question(:customer_history, :company, :booking, :current),
        question(:customers, :company, :customer, :current),
        question(:invitations, :company, :invitation, :current),
        question(:payments, :company, :attempt, :current),
        question(:receipts, :company, :receipt, :current),
        question(:passes, :company, :pass, :current),
        question(:certificates, :company, :certificate, :current),
        question(:segments, :company, :segment, :current),
        question(:campaigns, :company, :campaign, :current),
        question(:advertising, :company, :connection, :current),
        question(:payroll, :company, :statement, :current),
        question(:deliveries, :company, :delivery, :current),
        question(:audit, :company, :audit_event, :current),
        question(:exchange, :company, :exchange_file, :current),
        question(:waitlist, :company, :wait_entry, :current)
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
      policy: :network,
      lifecycle: lifecycle,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection: :reference,
      ordering: [{:position, :asc, :last}, {:target_id, :asc, :last}],
      traversal: :live,
      definition: "lib/ritmica/network/relations.ex",
      operations: %{page: profile}
    }
  end

  @targets %{
    records: :booking,
    customer_history: :booking,
    customers: :customer,
    invitations: :invitation,
    payments: :attempt,
    receipts: :receipt,
    passes: :pass,
    certificates: :certificate,
    segments: :segment,
    campaigns: :campaign,
    advertising: :connection,
    payroll: :statement,
    deliveries: :delivery,
    audit: :audit_event,
    exchange: :exchange_file,
    waitlist: :wait_entry
  }
  def verify(rows, kind, org) do
    rows(rows, kind, {:company, org}, Map.fetch!(@targets, kind))
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    if Ritmica.RelationRead.enabled?(:g) do
      :ok =
        Ritmica.RelationRead.projected_rows(
          Ritmica.Network.RelationDirectory,
          {:network, name},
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

defmodule Ritmica.Network.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [network: Ritmica.Network.Relations],
    cursor: Ritmica.RelationCursor
end
