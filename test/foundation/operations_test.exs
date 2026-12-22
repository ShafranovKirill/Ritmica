defmodule Ritmica.OperationsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Operations, OrganizationStorage}
  alias Ritmica.Payments.Attempt

  @now ~U[2026-12-22 12:00:00.000000Z]

  test "unscoped snapshot misses a studio payment with a colliding local ID" do
    a = provisioned_studio("diag-a")
    b = provisioned_studio("diag-b")
    first = attempt(a, :link, :succeeded)
    second = attempt(b, :link, :review)
    assert first.id == second.id

    assert %{oldest_unsettled_payment: nil, provider_work: %{payment_review: 0}} =
             Operations.snapshot(@now)

    check_pair(a, b)
  end

  test "shared tables isolate counts and oldest non-cash attempts" do
    a = studio("legacy-a")
    b = studio("legacy-b")
    attempt(a, :link, :canceled)
    attempt(b, :link, :review)
    check_pair(a, b)
  end

  defp check_pair(a, b) do
    attempt(a, :cash, :pending)
    attempt(a, :cash, :review)

    assert {:ok, %{oldest_unsettled_payment: nil, provider_work: %{payment_review: 0}}} =
             Operations.company_snapshot(a.org.id, @now)

    assert {:ok,
            %{
              oldest_unsettled_payment: %{organization_id: id, age_seconds: 60},
              provider_work: %{payment_review: 1}
            }} = Operations.company_snapshot(b.org.id, @now)

    assert id == b.org.id

    assert %{
             coverage: %{complete: true, checked: 2},
             provider_work: %{payment_review: 1},
             oldest_unsettled_payment: %{organization_id: ^id}
           } = Operations.full_snapshot(1)
  end

  test "one global queue query per pass and constant readiness cost" do
    alias Ritmica.QueryProbe
    assert {:ready, _, [_]} = QueryProbe.capture(&Operations.Readiness.status/0, self())
    for i <- 1..4, do: business(operator(), "probe-#{i}")
    assert {:ready, _, [_]} = QueryProbe.capture(&Operations.Readiness.status/0, self())
    {result, _, queries} = QueryProbe.capture(fn -> Operations.full_snapshot(2) end, self())
    assert result.coverage.checked == 4
    assert Enum.count(queries, &(QueryProbe.source(&1) == "oban_jobs")) == 1
    assert Enum.count(queries, &(QueryProbe.source(&1) == "payment_attempts")) == 8
  end

  test "empty fleet and verified zero are distinct" do
    assert %{coverage: %{complete: true, expected: 0}} = Operations.full_snapshot()
    studio("empty")

    assert %{
             coverage: %{complete: true, checked: 1},
             provider_work: %{payment_review: 0},
             oldest_unsettled_payment: nil
           } = Operations.full_snapshot()
  end

  test "ties use organization then attempt, earlier timestamps win" do
    a = studio("tie-a")
    b = studio("tie-b")
    attempt(b, :link, :review)
    first = attempt(a, :link, :pending)
    attempt(a, :link, :review)
    assert Operations.full_snapshot(1).oldest_unsettled_payment.attempt_id == first.id
    earlier = attempt(b, :link, :pending, -120)
    assert Operations.full_snapshot().oldest_unsettled_payment.attempt_id == earlier.id
  end

  test "bad versions and inaccessible schemas do not hide healthy routes or multiply jobs" do
    a = provisioned_studio("bad")
    b = studio("good")
    attempt(b, :link, :review)
    Repo.insert!(Oban.Job.new(%{}, worker: "Example", queue: :diagnostics))
    id = a.org.id

    version =
      Repo.query!(
        "SELECT schema_version FROM platform.organization_routes WHERE organization_id=$1",
        [id]
      ).rows
      |> hd()
      |> hd()

    version!(id, 99999)

    assert %{
             coverage: %{
               complete: false,
               checked: 1,
               skipped: 1,
               errors: %{^id => :unsupported_organization_schema}
             },
             queues: queues,
             provider_work: %{payment_review: 1}
           } = Operations.full_snapshot(1)

    assert [%{count: 1}] = Enum.filter(queues, &(&1.queue == "diagnostics"))
    version!(id, version)
    prefix = OrganizationStorage.studio_prefix(id)
    Repo.query!("ALTER SCHEMA #{prefix} RENAME TO unavailable")

    assert %{
             coverage: %{complete: false, checked: 1, errors: %{^id => :storage_unavailable}},
             provider_work: %{payment_review: 1}
           } = Operations.full_snapshot(1)

    Repo.query!("ALTER SCHEMA unavailable RENAME TO #{prefix}")
    assert %{coverage: %{complete: true, checked: 2, skipped: 0}} = Operations.full_snapshot(1)
  end

  test "continuation detects changed sources and new routes beyond the upper bound" do
    alias Ritmica.Operations.Coverage
    a = studio("moving")
    b = studio("stable")
    assert {:more, next} = Coverage.page(Coverage.start(), 1, &Operations.company_snapshot/1)
    assert {:ok, _} = Ritmica.OrganizationSchemaFixture.create_current(a.org.id)
    c = studio("created")

    assert {:done, {coverage, [verified]}} =
             Coverage.page(next, 1, &Operations.company_snapshot/1)

    refute coverage.complete
    assert coverage.upper_id == b.org.id
    assert verified.organization_id == b.org.id
    assert coverage.errors == %{a.org.id => "changed", c.org.id => "created"}
    assert Operations.full_snapshot().coverage.complete
  end

  defp version!(id, version) do
    Repo.query!(
      "UPDATE platform.organization_routes SET schema_version=$2 WHERE organization_id=$1",
      [id, version]
    )
  end

  defp attempt(s, kind, status, seconds \\ -60) do
    {:ok, row} =
      OrganizationStorage.run(s.org.id, fn ->
        {:ok,
         Repo.insert!(%Attempt{
           organization_id: s.org.id,
           customer_id: s.customer.id,
           reference: Ecto.UUID.generate(),
           status: status,
           kind: kind,
           amount_minor: 500,
           currency: "RUB",
           inserted_at: DateTime.add(@now, seconds)
         })}
      end)

    row
  end
end
