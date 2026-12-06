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
          (j.worker == "Ritmica.Payments.Worker" and fragment("?->>'kind' = 'visit'", j.args) and
             fragment("(?->>'id')::bigint", j.args) in subquery(visit_ids)) or
            (j.worker == "Ritmica.Scheduling.Projection" and
               fragment("(?->>'id')::bigint", j.args) in subquery(projections))
      )
    )

    tables = ~w(cash_entries payment_receipts payment_shares pass_entries pass_visits visit_passes
      payment_attempts booking_events booking_commands bookings performer_occupancies availability_days benefit_types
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
