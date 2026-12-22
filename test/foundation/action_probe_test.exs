defmodule Ritmica.ActionProbeTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures
  alias Ritmica.{ActionProbe, QueryProbe, OrganizationStorage, Organizations, Scheduling}
  @endpoint RitmicaWeb.Endpoint

  setup do
    :ok = ActionProbe.attach()

    :ok =
      :telemetry.attach_many(
        __MODULE__,
        [[:ritmica, :action_trace], [:ritmica, :action]],
        &__MODULE__.collect/4,
        self()
      )

    on_exit(fn ->
      :telemetry.detach(__MODULE__)
      :telemetry.detach(ActionProbe)
    end)

    capture_workplace_mail()
  end

  def collect(event, values, meta, pid), do: send(pid, {List.last(event), self(), values, meta})

  test "two HTTP dispatches, navigation and events are scoped independently" do
    s = Ritmica.ReadProfile.managed(:pro)
    conn = staff_conn(s.owner, "trace@example.test")
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"

    tasks =
      for _ <- 1..2,
          do:
            Task.async(fn ->
              QueryProbe.capture(fn -> get(conn, path) end, self())
            end)

    ids =
      for task <- tasks do
        {resp, _, queries} = Task.await(task)
        pid = task.pid
        assert_receive {:action, ^pid, values, labels}
        assert labels == %{kind: :http, outcome: :stop}
        assert values.sql == length(queries)
        assert values.rows == Enum.sum_by(queries, & &1.rows)
        assert values.bytes == byte_size(resp.resp_body)
        assert_in_delta values.pool / 1_000_000, Enum.sum_by(queries, & &1.pool), 0.0001
        assert_receive {:action_trace, ^pid, _, %{trace: trace}}
        trace
      end

    assert length(Enum.uniq(ids)) == 2
    {:ok, v, _} = live(conn, path)
    pid = v.pid
    assert_receive {:action, ^pid, _, %{kind: :connect}}
    render_patch(v, path)
    assert_receive {:action, ^pid, _, %{kind: :navigation}}

    for _ <- 1..2 do
      render_hook(v, "profile-unknown", %{"secret" => "private"})
    end

    assert_receive {:action_trace, ^pid, _, %{kind: :event, trace: a}}
    assert_receive {:action_trace, ^pid, _, %{kind: :event, trace: b}}
    refute a == b
  end

  @tag capture_log: true
  test "failure clears context and isolates a broken metric consumer" do
    :ok = :telemetry.attach(:broken_test, [:ritmica, :action], &__MODULE__.broken/4, nil)
    assert_raise RuntimeError, fn -> ActionProbe.span(:command, fn -> raise "failed" end) end
    assert_receive {:action, _, _, %{outcome: :exception}}
    assert ActionProbe.job_meta() == %{}
    assert :ok = ActionProbe.span(:command, fn -> :ok end)
    assert_receive {:action, _, %{sql: 0}, %{outcome: :stop}}
  end

  def broken(_, _, _, _), do: raise("broken")

  test "queued scheduling job retains only the triggering trace" do
    s = provisioned_studio("trace-job")
    public!(s)
    p = performer(s)
    shift(s, p)

    {:ok, _} =
      OrganizationStorage.run(s.org.id, fn ->
        Scheduling.BookingWeek.read(s.org.id, s.branch.id, s.service.id, :any, s.day, s.day, nil)
      end)

    {:ok, _} =
      ActionProbe.span(:command, fn ->
        Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
          time_zone: "Asia/Yekaterinburg"
        })
      end)

    assert_receive {:action_trace, _, _, %{kind: :command, trace: trace}}

    job =
      Enum.find(
        Repo.all(Oban.Job),
        &(&1.worker == "Ritmica.Scheduling.Projection" and &1.meta["action_trace"] == trace)
      )

    assert job.meta["action_trace"] == trace

    assert :ok =
             Oban.Testing.perform_job(%{job | attempted_at: DateTime.utc_now(), attempt: 1},
               repo: Repo
             )

    assert_receive {:action_trace, _, %{sql: n}, %{kind: :job, cause: ^trace}}
    assert n > 0
  end
end
