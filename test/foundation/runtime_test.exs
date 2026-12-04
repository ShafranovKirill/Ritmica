defmodule Ritmica.RuntimeTest do
  use Ritmica.DataCase, async: false
  import Ecto.Query

  alias Ritmica.{Audit, Blocks, Organizations}

  defmodule TestWorker do
    use Oban.Worker, queue: :runtime_check

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"actor_id" => actor_id, "organization_id" => organization_id}}) do
      with {:ok, _} <- Audit.record(actor_id, organization_id, "test.job_completed"), do: :ok
    end
  end

  test "the readiness endpoint checks migrated PostgreSQL" do
    response = :get |> Plug.Test.conn("/health/ready") |> RitmicaWeb.Endpoint.call([])
    assert response.status == 200
    assert Jason.decode!(response.resp_body) == %{"status" => "ready"}
  end

  test "an Oban job rolls back with its command, and accepted jobs run after a block is disabled" do
    operator = operator()
    %{org: organization} = business(operator)

    assert {:error, :block_disabled} =
             Blocks.with_enabled(organization.id, :payments, fn ->
               flunk("disabled block admitted a command")
             end)

    assert {:ok, _} = Organizations.set_blocks(operator.id, organization.id, [:payments])

    enqueue = fn ->
      Oban.insert(TestWorker.new(%{organization_id: organization.id, actor_id: operator.id}))
    end

    assert {:error, :rejected} =
             Blocks.with_enabled(organization.id, :payments, fn ->
               assert {:ok, _} = enqueue.()
               {:error, :rejected}
             end)

    refute Repo.exists?(from(j in Oban.Job, where: j.worker == ^inspect(TestWorker)))
    assert %{success: 0, failure: 0} = Oban.drain_queue(queue: :runtime_check)

    assert {:ok, job} = Blocks.with_enabled(organization.id, :payments, enqueue)
    assert {:ok, _} = Organizations.set_blocks(operator.id, organization.id, [])
    assert {:error, :block_disabled} = Blocks.with_enabled(organization.id, :payments, enqueue)
    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :runtime_check)
    assert Repo.get!(Oban.Job, job.id).state == "completed"

    assert Repo.exists?(
             from(event in Audit,
               where:
                 event.organization_id == ^organization.id and
                   event.action == "test.job_completed"
             )
           )
  end
end
