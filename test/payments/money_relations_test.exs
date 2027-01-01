defmodule Ritmica.MoneyRelationsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Bookings, Identity, Organizations, Payments, RelationRead, Repo}
  alias Ritmica.Payments.{Attempt, CashEntry, Receipt, Share}

  @prior [:a, :s, :p, :c, :d, :v]
  @variants [@prior, [:m], @prior ++ [:m], @prior]

  test "a rollback, first posting, replay and disabling M leave exactly one ledger entry" do
    s = studio("money-replay")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:payments])
    trainer = performer(s)
    shift(s, trainer)

    {:ok, [id]} =
      Bookings.book(a, o, "visit", s.customer.id, [selection(s, moment(s, ~T[10:00:00]), trainer)])

    post = fn -> Payments.charge(a, o, "collect", [id], :cash) end

    assert {:error, :abort} =
             Repo.transaction(fn ->
               assert {:ok, %{status: :succeeded}} = RelationRead.during([:m], nil, post)
               Repo.rollback(:abort)
             end)

    for schema <- [Attempt, Share, Receipt, CashEntry],
        do: assert(Repo.aggregate(schema, :count) == 0)

    assert {:ok, result} = RelationRead.during([:m], nil, post)
    attempt = Repo.one!(Attempt)

    values =
      for groups <- @variants do
        RelationRead.during(groups, nil, fn ->
          assert {:ok, ^result} = post.()
          assert {:ok, detail} = Payments.operation_details(a, o, s.branch.id, attempt.id)
          assert {:ok, booking} = Payments.booking_details(a, o, id)
          assert {:ok, finance} = Payments.visit_finance(a, o, id)
          {detail, booking, finance}
        end)
      end

    assert length(Enum.uniq(values)) == 1

    for schema <- [Attempt, Share, Receipt, CashEntry],
        do: assert(Repo.aggregate(schema, :count) == 1)

    assert %{currency: "RUB", amount_minor: 150_000} = Repo.one!(CashEntry)

    desk = account("Desk")
    grant(s.owner, s.org, desk, :admin, [s.branch])

    {:ok, _} =
      Identity.update_role(
        s.operator.id,
        o,
        :admin,
        %{"journal" => true, "finance" => true},
        :any
      )

    assert {:ok, _} = Payments.visit_finance(desk.id, o, id)

    {:ok, _} =
      Identity.update_role(
        s.operator.id,
        o,
        :admin,
        %{"journal" => true, "finance" => false},
        :any
      )

    for groups <- @variants do
      RelationRead.during(groups, nil, fn ->
        assert {:ok, _} = Ritmica.Scheduling.Journal.list(desk.id, o, s.branch.id, s.day, :day)
        assert {:error, _} = Payments.visit_finance(desk.id, o, id)
        assert {:error, _} = Payments.operation_details(desk.id, o, s.branch.id, attempt.id)
        assert {:error, _} = Payments.charge(desk.id, o, "desk", [id], :cash)
      end)
    end

    assert Repo.aggregate(CashEntry, :count) == 1
  end

  test "private money sources reject fabricated authority and retain the final dependency" do
    alias Ritmica.Money.Relations
    assert {:error, :forbidden} = Relations.read(%{}, %{})
    assert {:error, :forbidden} = Relations.load_set(%{}, %{})

    RelationRead.during([:m], fn e -> send(self(), e.key) end, fn ->
      rows = for id <- 1..2001, do: %{id: id}
      assert ^rows = Relations.cash(rows, 1)
      for _ <- 1..2, do: assert_received({:money, :cash_entries})
      assert Relations.blocked?(1, 2, true)
      assert_received {:money, :dependent_services}
    end)
  end
end
