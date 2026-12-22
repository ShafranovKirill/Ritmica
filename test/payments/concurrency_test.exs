defmodule Ritmica.PaymentsConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Ritmica.SchedulingFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{BenefitTypes, Bookings, Organizations, Passes, Payments, Repo}
  alias Ritmica.Payments.{Pass, Visit}
  alias Ritmica.Scheduling.Booking

  test "two independent PostgreSQL transactions cannot reserve the last visit twice" do
    {s, pass, requests} =
      unboxed(fn ->
        s = studio("race-last-visit")
        on_exit(fn -> unboxed(fn -> cleanup(s) end) end)

        {:ok, _} =
          Organizations.set_blocks(s.operator.id, s.org.id, [:passes_and_gift_cards])

        trainer = performer(s)
        shift(s, trainer)

        {:ok, [type]} =
          BenefitTypes.create(
            s.owner.id,
            s.org.id,
            "type",
            %{kind: :pass, name: "One visit", currency: "RUB"},
            %{visits: 1}
          )

        {:ok, pass} =
          BenefitTypes.issue(s.owner.id, s.org.id, s.branch.id, "issue", type, s.customer.id, nil)

        assert {:ok, ^pass} =
                 BenefitTypes.issue(
                   s.owner.id,
                   s.org.id,
                   s.branch.id,
                   "issue",
                   type,
                   s.customer.id,
                   nil
                 )

        {:ok, second} =
          Organizations.create_branch(s.owner.id, s.org.id, %{
            name: "East",
            time_zone: "Asia/Yekaterinburg"
          })

        east = %{s | branch: second}
        east_trainer = performer(east, "East trainer")
        shift(east, east_trainer)
        east_request = selection(east, moment(east, ~T[10:00:00]), east_trainer)

        assert {:error, :pass_unavailable} =
                 Bookings.book_with_pass(
                   s.owner.id,
                   s.org.id,
                   "east",
                   s.customer.id,
                   [east_request],
                   pass.id
                 )

        requests = for t <- [~T[10:00:00], ~T[11:00:00]], do: selection(s, moment(s, t), trainer)
        {s, pass, requests}
      end)

    results =
      race(requests, fn request, n ->
        Bookings.book_with_pass(
          s.owner.id,
          s.org.id,
          "visit-#{n}",
          s.customer.id,
          [request],
          pass.id
        )
      end)

    assert [{:ok, [id]}] = Enum.filter(results, &match?({:ok, [_]}, &1))
    assert {:error, :pass_unavailable} in results

    unboxed(fn ->
      assert %Pass{available: 0} = Repo.get!(Pass, pass.id)
      assert Repo.aggregate(from(v in Visit, where: v.pass_id == ^pass.id), :count) == 1

      assert [^id] =
               Repo.all(from(b in Booking, where: b.organization_id == ^s.org.id, select: b.id))

      {request, winner} =
        Enum.find(Enum.with_index(requests), fn {_, n} -> Enum.at(results, n) == {:ok, [id]} end)

      assert {:ok, [^id]} =
               Bookings.book_with_pass(
                 s.owner.id,
                 s.org.id,
                 "visit-#{winner}",
                 s.customer.id,
                 [request],
                 pass.id
               )

      assert {:ok, [^id]} = Bookings.cancel(s.owner.id, s.org.id, "reverse", id, "studio")
      assert {:ok, [^id]} = Bookings.cancel(s.owner.id, s.org.id, "reverse", id, "studio")
      assert {:error, _} = Bookings.cancel(s.owner.id, s.org.id, "reverse-again", id, "studio")

      assert {:ok,
              %{
                pass: %{available: 1},
                entries: [issue, debit, reversal],
                booking_branches: branches
              }} =
               Passes.history(s.owner.id, s.org.id, pass.id)

      assert [1, -1, 1] == Enum.map([issue, debit, reversal], & &1.delta)
      assert %{^id => branch} = branches
      assert branch == s.branch.id
      assert issue.actor_id == s.owner.id and debit.actor_id == s.owner.id
    end)
  end

  test "cancellation and checkout serialize against the original visit snapshot" do
    {s, booking, snapshot} =
      unboxed(fn ->
        s = studio("race-cancel")
        on_exit(fn -> unboxed(fn -> cleanup(s) end) end)
        trainer = performer(s)
        shift(s, trainer)
        {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:payments])

        {:ok, [id]} =
          Bookings.book(s.owner.id, s.org.id, "book", s.customer.id, [
            selection(s, moment(s, ~T[10:00:00]), trainer)
          ])

        before = Repo.get!(Booking, id)
        offer(s, trainer, s.branch, %{price_minor: 250_000, public: true})
        {s, id, before}
      end)

    [cancel, charge] =
      race([:cancel, :charge], fn
        :cancel, _ -> Bookings.cancel(s.owner.id, s.org.id, "cancel", booking, "studio")
        :charge, _ -> Payments.charge(s.owner.id, s.org.id, "pay", [booking], :cash)
      end)

    assert {:ok, [^booking]} = cancel

    unboxed(fn ->
      assert {:ok, [^booking]} =
               Bookings.cancel(s.owner.id, s.org.id, "cancel", booking, "studio")

      assert ^charge = Payments.charge(s.owner.id, s.org.id, "pay", [booking], :cash)
      current = Repo.get!(Booking, booking)
      assert current.status == :cancelled
      assert current.terms == snapshot.terms
      assert current.price_minor == snapshot.price_minor and snapshot.price_minor == 150_000
      assert {:ok, entries} = Payments.journal(s.owner.id, s.org.id, s.branch.id)

      case charge do
        {:error, :invalid_booking_state} ->
          assert entries == []

        {:ok, %{status: :succeeded}} ->
          assert Enum.sort(Enum.map(entries, &{&1.kind, &1.amount_minor})) == [
                   charge: 150_000,
                   refund: 150_000
                 ]
      end
    end)
  end

  test "two independent PostgreSQL transactions cannot both register payment for one booking" do
    {s, booking} =
      unboxed(fn ->
        s = studio("race-cash")
        on_exit(fn -> unboxed(fn -> cleanup(s) end) end)
        trainer = performer(s)
        shift(s, trainer)
        {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:payments])

        {:ok, [id]} =
          Bookings.book(s.owner.id, s.org.id, "book", s.customer.id, [
            selection(s, moment(s, ~T[10:00:00]), trainer)
          ])

        {s, id}
      end)

    results =
      race([:one, :two], fn _, n ->
        Payments.charge(s.owner.id, s.org.id, "charge-#{n}", [booking], :cash)
      end)

    assert [{:ok, %{status: :succeeded}}] = Enum.filter(results, &match?({:ok, _}, &1))
    assert {:error, :already_charged} in results

    unboxed(fn ->
      assert {:ok, [%{amount_minor: 150_000}]} =
               Payments.journal(s.owner.id, s.org.id, s.branch.id)
    end)
  end

  test "a reader shares the organization and product with another authorized reader" do
    unboxed(fn ->
      {s, pass} = pass_studio("readers")

      assert {:ok, _} =
               Repo.transact(fn ->
                 {:ok, _} = Passes.history(s.owner.id, s.org.id, pass.id)

                 [result] =
                   race([pass.id], fn id, _ ->
                     Payments.BenefitCard.get(s.owner.id, s.org.id, s.branch.id, :pass, id)
                     |> then(fn {:ok, _} -> Passes.history(s.owner.id, s.org.id, id) end)
                   end)

                 assert {:ok, %{pass: %{available: 1}}} = result
               end)
    end)
  end

  test "a read queued behind revocation cannot use the former membership" do
    unboxed(fn ->
      actor = Ritmica.TestFixtures.account()
      on_exit(fn -> unboxed(fn -> Repo.delete!(actor) end) end)
      {s, pass} = pass_studio("revoke-reader")
      Ritmica.TestFixtures.grant(s.owner, s.org, actor, :admin, [s.branch])
      assert {:ok, _} = Passes.history(actor.id, s.org.id, pass.id)
      parent = self()

      {:ok, reader} =
        Repo.transact(fn ->
          {:ok, _} = Ritmica.Identity.revoke_member(s.owner.id, s.org.id, actor.id)

          reader =
            Task.async(fn ->
              unboxed(fn ->
                %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
                send(parent, {:reading, pid})
                Passes.history(actor.id, s.org.id, pass.id)
              end)
            end)

          assert_receive {:reading, pid}, 5000

          assert Enum.any?(1..200, fn _ ->
                   Process.sleep(5)

                   Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows ==
                     [[true]]
                 end)

          {:ok, reader}
        end)

      assert {:error, :forbidden} = Task.await(reader)

      assert {:error, :forbidden} =
               Payments.BenefitCard.get(actor.id, s.org.id, s.branch.id, :pass, pass.id)
    end)
  end

  test "replayed debit and cancellation with a reader never produce a torn ledger" do
    {s, pass, request} =
      unboxed(fn ->
        {s, pass} = pass_studio("cancel-reader")
        trainer = performer(s)
        shift(s, trainer)
        {s, pass, selection(s, moment(s, ~T[10:00:00]), trainer)}
      end)

    a = s.owner.id
    o = s.org.id

    assert [{:ok, [id]}, {:ok, [id]}] =
             race([1, 2], fn _, _ ->
               Bookings.book_with_pass(a, o, "same-command", s.customer.id, [request], pass.id)
             end)

    assert [{:ok, [^id]}, {:ok, [^id]}, {:ok, snapshot}] =
             race([:cancel, :cancel, :read], fn
               :cancel, _ -> Bookings.cancel(a, o, "cancel", id, "studio")
               :read, _ -> Passes.history(a, o, pass.id)
             end)

    assert Enum.map(snapshot.entries, & &1.delta) in [[1, -1], [1, -1, 1]]
    assert snapshot.pass.available == Enum.sum_by(snapshot.entries, & &1.delta)

    unboxed(fn ->
      {:ok, final} = Passes.history(a, o, pass.id)
      assert final.pass.available == 1
      assert Enum.map(final.entries, & &1.delta) == [1, -1, 1]

      assert [:confirmed, :cancelled] ==
               Repo.all(
                 from(e in Ritmica.Scheduling.Event,
                   where: e.booking_id == ^id,
                   order_by: e.id,
                   select: e.kind
                 )
               )

      refute Repo.exists?(from(e in Payments.CashEntry, where: e.organization_id == ^o))
    end)
  end

  @tag timeout: 300_000
  test "read a pass during an uncommitted last debit on separate backends" do
    assert Repo.config()[:database] == "ritmica_test"
    bench = System.get_env("RITMICA_BENCH")

    unboxed(fn ->
      for n <- if(bench, do: [100, 10_000], else: [2]) do
        {fixture, {s, pass, another, other, remote, request}} =
          :timer.tc(fn ->
            {s, pass} = pass_studio("parallel-#{n}")
            {other, remote} = pass_studio("independent-#{n}")
            trainer = performer(s)
            shift(s, trainer)
            request = selection(s, moment(s, ~T[10:00:00]), trainer)
            now = DateTime.utc_now()

            extra =
              for _ <- 2..n,
                  do: %{
                    organization_id: s.org.id,
                    customer_id: s.customer.id,
                    actor_id: s.owner.id,
                    total: 1,
                    available: 1,
                    late_restore: false,
                    no_show_restore: false,
                    inserted_at: now,
                    updated_at: now
                  }

            [another | _] =
              extra
              |> Enum.chunk_every(500)
              |> Enum.flat_map(fn rows ->
                {_, passes} = Repo.insert_all(Pass, rows, returning: [:id])

                Repo.insert_all(
                  Ritmica.Payments.PassEntry,
                  for p <- passes do
                    %{
                      organization_id: s.org.id,
                      pass_id: p.id,
                      actor_id: s.owner.id,
                      operation: "issue",
                      delta: 1,
                      inserted_at: now,
                      updated_at: now
                    }
                  end
                )

                passes
              end)

            {s, pass, another, other, remote, request}
          end)

        for _ <- 1..if(bench, do: 32, else: 1),
            {name, target, product} <- [
              {:same, s, pass},
              {:another, s, another},
              {:remote, other, remote}
            ] do
          probe_debit(s, pass, request, name, target, product)
        end

        Ritmica.QueryProbe.save("concurrent-#{n}", fixture / 1000)
      end
    end)
  end

  defp pass_studio(slug) do
    s = studio(slug)
    on_exit(fn -> unboxed(fn -> cleanup(s) end) end)
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:passes_and_gift_cards])
    {:ok, pass} = Passes.issue(s.owner.id, s.org.id, "initial", s.customer.id, %{visits: 1})
    {s, pass}
  end

  defp probe_debit(s, pass, request, name, target, product) do
    alias Ritmica.QueryProbe
    parent = self()

    reader =
      Task.async(fn ->
        unboxed(fn ->
          %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:backend, pid})
          assert_receive :read, 5000

          QueryProbe.capture(
            fn ->
              Passes.history(target.owner.id, target.org.id, product.id)
            end,
            self()
          )
        end)
      end)

    assert_receive {:backend, pid}, 5000
    %{rows: [[writer]]} = Repo.query!("SELECT pg_backend_pid()")
    assert writer != pid

    # Keep one real command open for the observation window. Roll back its
    # enclosing transaction so all iterations start with the same ledger.
    assert {:error, wait} =
             Repo.transact(fn ->
               assert {:ok, [_]} =
                        QueryProbe.measure(
                          :debit,
                          fn ->
                            Bookings.book_with_pass(
                              s.owner.id,
                              s.org.id,
                              "debit",
                              s.customer.id,
                              [request],
                              pass.id
                            )
                          end,
                          self()
                        )

               assert Repo.get!(Pass, pass.id).available == 0
               send(reader.pid, :read)
               Process.sleep(12)

               %{rows: [[wait]]} =
                 Repo.query!(
                   "SELECT coalesce(max(extract(epoch from (clock_timestamp() - waitstart))*1000)::float8,0) FROM pg_locks WHERE pid=$1 AND NOT granted",
                   [pid]
                 )

               {:error, wait}
             end)

    {{:ok, history}, time, qs} = Task.await(reader)
    assert history.pass.available == 1
    assert Enum.map(history.entries, & &1.delta) == [1]
    QueryProbe.record(name, time, qs, wait)
  end

  defp race(inputs, callback) do
    parent = self()

    tasks =
      for {input, n} <- Enum.with_index(inputs) do
        Task.async(fn ->
          unboxed(fn ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(parent, {:ready, self(), backend})
            assert_receive :start, 5_000
            callback.(input, n)
          end)
        end)
      end

    backends =
      for task <- tasks do
        pid = task.pid
        assert_receive {:ready, ^pid, backend}, 5_000
        backend
      end

    assert Enum.uniq(backends) == backends
    Enum.each(tasks, &send(&1.pid, :start))
    Task.await_many(tasks, 10_000)
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp cleanup(s) do
    org = s.org.id
    visit_ids = from(v in Visit, where: v.organization_id == ^org, select: v.id)

    projections =
      from(p in Ritmica.Scheduling.Projection, where: p.organization_id == ^org, select: p.id)

    Repo.delete_all(
      from(j in Oban.Job,
        where:
          (j.queue == "availability" and
             fragment("?->>'organization_id'", j.args) == ^to_string(org)) or
            (j.worker == "Ritmica.Payments.Worker" and fragment("?->>'kind' = 'visit'", j.args) and
               fragment("(?->>'id')::bigint", j.args) in subquery(visit_ids)) or
            (j.worker == "Ritmica.Scheduling.Projection" and
               fragment("(?->>'id')::bigint", j.args) in subquery(projections))
      )
    )

    tables =
      ~w(cash_entries payment_receipts booking_events payment_refunds payment_decisions payment_shares pass_entries pass_visits visit_passes
      payment_attempts booking_commands bookings performer_occupancies availability_days availability_scopes benefit_types
      schedule_rules customers offerings service_branches services service_categories performer_branches performers audit_events
      invitation_branches membership_branches invitations memberships branches)

    Enum.each(tables, fn table ->
      Repo.delete_all(from(r in table, where: r.organization_id == ^org))
    end)

    Repo.delete!(s.org)
    Repo.delete!(s.owner)
    Repo.delete!(s.operator)
  end
end
