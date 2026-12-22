defmodule Ritmica.AvailabilityReadTest do
  use ExUnit.Case, async: false
  import Ritmica.SchedulingFixtures
  import Ritmica.ReadProfile

  alias Ritmica.Scheduling.{
    AvailabilityRead,
    AvailabilityRecovery,
    AvailabilityScope,
    Projection,
    Calendar
  }

  alias Ritmica.Repo

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, isolation: "REPEATABLE READ")

    :ok =
      :telemetry.attach(
        __MODULE__,
        [:ritmica, :scheduling, :rollout],
        &__MODULE__.record/4,
        self()
      )

    on_exit(fn ->
      :telemetry.detach(__MODULE__)
      Application.delete_env(:ritmica, :availability_rollout)
    end)
  end

  def record(_, counts, meta, pid), do: send(pid, {counts, meta})

  for mode <- [:master, :pro], layout <- [:public, :studio] do
    @mode mode
    @layout layout
    test "#{mode} #{layout} fallback, mixed, complete and rollback" do
      s = if @layout == :studio, do: managed(@mode), else: setup_studio(studio("compare", @mode))
      p = populate(s, 1..1).person
      org = s.org.id
      b = s.branch.id
      days = Date.range(s.day, Date.add(s.day, 1))

      {:ok, branch} =
        Ritmica.Scheduling.Scope.branch(:system, org, b, :read,
          prefix: Ecto.get_meta(s.branch, :prefix)
        )

      assert branch.schedule_mode == @mode

      set = fn policy ->
        Application.put_env(:ritmica, :availability_rollout, %{org => policy})
      end

      direct = Calendar.period_windows(branch, [p.id], days, 0)
      refute elem(direct, 0)[{p.id, s.day}].free == []
      read = fn consumer -> AvailabilityRead.period(branch, [p.id], days, consumer) end

      for {day, n} <- Enum.with_index(days) do
        set.(%{day: :shadow})
        assert ^direct = read.(:day)
        assert_received {%{hits: ^n}, %{outcome: :equal}}
        assert {:ok, _} = Projection.register_day(org, b, p.id, day)
        assert {:ok, 1} = AvailabilityScope.rebuild(org, b)
      end

      for consumer <- [:day, :journal, :period], path <- [:shadow, :pilot] do
        set.(%{consumer => path})
        assert ^direct = read.(consumer)
        assert_received {%{hits: 2}, %{mode: ^path}}
      end

      row =
        Repo.get_by!(Ritmica.Scheduling.AvailabilityBuild, [organization_id: org, day: s.day],
          prefix: Ecto.get_meta(branch, :prefix)
        )

      set.(%{day: :shadow})
      row = Repo.update!(Ecto.Changeset.change(row, free: []))
      assert ^direct = read.(:day)
      assert_received {%{hits: 2}, %{outcome: :mismatch}}
      Repo.update!(Ecto.Changeset.change(row, format_version: 99))
      set.(%{day: :pilot})
      assert ^direct = read.(:day)
      assert_received {%{hits: 1}, %{outcome: :pilot}}

      set.(%{registration: false, warm: false, day: :pilot})
      assert {:error, :disabled} = Projection.register_day(org, b, p.id, s.day)
      assert {:error, :disabled} = AvailabilityRecovery.warm(org, b, p.id)
      assert ^direct = read.(:day)
      refute_received {_, %{mode: :pilot}}
      assert {:ok, 1} = AvailabilityRecovery.rotate(org)
      set.(%{day: :shadow})
      assert ^direct = read.(:day)
      assert_received {%{hits: 0}, _}
      assert {:ok, _} = Projection.register_day(org, b, p.id, s.day)
      assert {:ok, 1} = AvailabilityScope.rebuild(org, b)
      assert ^direct = read.(:day)
      assert_received {%{hits: 1}, %{outcome: :equal}}

      set.(%{day: :pilot})
      request = [selection(s, moment(s, ~T[13:00:00]), p)]

      assert {:ok, [visit]} =
               Ritmica.Bookings.book(s.owner.id, org, "stopped", s.customer.id, request)

      assert {:ok, [^visit]} =
               Ritmica.Bookings.book(s.owner.id, org, "stopped", s.customer.id, request)

      changed = Calendar.period_windows(branch, [p.id], days, 0)
      refute changed == direct
      assert ^changed = read.(:day)
      assert_received {%{hits: 0}, %{outcome: :pilot}}
      assert {:ok, [_]} = Ritmica.Bookings.cancel(s.owner.id, org, "stop-cancel", visit, "studio")
      assert ^direct = read.(:day)
      assert_received {%{hits: 0}, %{outcome: :pilot}}
    end
  end
end

defmodule Ritmica.RolloutLiveTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures
  import Ritmica.ReadProfile
  alias Ritmica.Scheduling.{AvailabilityScope, Projection}
  @endpoint RitmicaWeb.Endpoint
  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Ritmica.Repo, isolation: "REPEATABLE READ")
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Ritmica.Repo, {:shared, self()})
    capture_workplace_mail()

    :ok =
      :telemetry.attach(
        __MODULE__,
        [:ritmica, :scheduling, :rollout],
        &Ritmica.AvailabilityReadTest.record/4,
        self()
      )

    on_exit(fn ->
      :telemetry.detach(__MODULE__)
      Application.delete_env(:ritmica, :availability_rollout)
    end)
  end

  for mode <- [:master, :pro], layout <- [:public, :studio] do
    @mode mode
    @layout layout
    test "#{mode} #{@layout} live switch" do
      s =
        if @layout == :studio,
          do: managed(@mode),
          else: setup_studio(Ritmica.SchedulingFixtures.studio("compare", @mode))

      publish(s)
      p = populate(s, 1..1).person
      o = s.org.id
      b = s.branch.id

      for offset <- -1..1 do
        {:ok, _} = Projection.register_day(o, b, p.id, Date.add(s.day, offset))
        {:ok, 1} = AvailabilityScope.rebuild(o, b)
      end

      for {consumer, url} <- [
            day: path(s, %{}),
            period: "/public/#{s.org.slug}/f/day/availability?view=nearby&branch_id=#{b}"
          ] do
        expected = get(build_conn(), url) |> json_response(200)

        for mode <- [:shadow, :pilot] do
          Application.put_env(:ritmica, :availability_rollout, %{o => %{consumer => mode}})
          assert expected == get(build_conn(), url) |> json_response(200)
          assert_received {_, %{mode: ^mode, consumer: ^consumer, outcome: result}}
          assert result in [:equal, :pilot]
        end
      end

      conn = staff_conn(s.owner, "rollout@example.test")
      root = "/panel/companies/#{o}/locations/#{b}/journal?day="
      url = root <> to_string(s.day)
      Application.put_env(:ritmica, :availability_rollout, %{o => %{journal: :shadow}})
      {:ok, v, _} = live(conn, url)
      assert_received {%{hits: hits}, %{consumer: :journal, outcome: :equal}}
      assert hits > 0
      Application.put_env(:ritmica, :availability_rollout, %{o => %{journal: :pilot}})
      render_patch(v, root <> to_string(Date.add(s.day, 1)))
      assert_received {_, %{consumer: :journal, outcome: :pilot}}
      Application.delete_env(:ritmica, :availability_rollout)
      render_patch(v, url)
      refute_received {_, %{consumer: :journal, outcome: :pilot}}
      assert [%{booking: %{id: visit}}] = :sys.get_state(v.pid).socket.assigns.rows

      if @mode == :pro do
        for role <- [:admin, :performer] do
          worker = Ritmica.TestFixtures.account("Staff")
          Ritmica.TestFixtures.grant(s.owner, s.org, worker, role, [s.branch])

          if role == :performer do
            {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, o, p.id, worker.id)
          end

          Application.put_env(:ritmica, :availability_rollout, %{o => %{journal: :shadow}})
          {:ok, tab, _} = live(staff_conn(worker, "#{role}@example.test"), url)
          assert_received {_, %{consumer: :journal, outcome: :equal}}
          assert [%{booking: %{id: ^visit}}] = :sys.get_state(tab.pid).socket.assigns.rows
        end
      end
    end
  end
end
