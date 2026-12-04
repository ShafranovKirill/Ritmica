defmodule Ritmica.SchedulingConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures, only: [add_branch: 1]

  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Bookings, Customers, Publication, PublicBooking, Repo, Waitlist}
  alias Ritmica.Scheduling.{Booking, Event, Occupancy, Projection}

  test "two independent PostgreSQL transactions compete for the last place and the winner can retry" do
    s = setup_studio!("race-seat")

    selection =
      unboxed(fn ->
        public!(s)
        trainer = performer(s)
        shift(s, trainer)
        %{sessions: [session]} = series(s, trainer, [moment(s, ~T[10:00:00])], 1)
        %{branch_id: s.branch.id, session_id: session.id}
      end)

    guest = %{name: "Public booking", phone: "+79991234568"}

    commands = [
      fn -> Bookings.book(s.owner.id, s.org.id, "a", s.customer.id, [selection]) end,
      fn -> Bookings.public_book(s.org.slug, "b", guest, [selection]) end
    ]

    results = race(commands)

    assert [{{:ok, [id]}, winner}] =
             results
             |> Enum.with_index()
             |> Enum.filter(&match?({{:ok, [_]}, _}, &1))

    assert Enum.at(results, 1 - winner) == {:error, {:unavailable, [selection]}}
    assert {:ok, [^id]} = unboxed(Enum.at(commands, winner))

    unboxed(fn ->
      assert Repo.aggregate(from(b in Booking, where: b.organization_id == ^s.org.id), :count) ==
               1

      assert Repo.aggregate(from(e in Event, where: e.organization_id == ^s.org.id), :count) == 1
    end)
  end

  test "independent transactions cannot double-book an individual across branches and PostgreSQL enforces it directly" do
    s = setup_studio!("race-interval")

    {trainer, second, first_request, second_request} =
      unboxed(fn ->
        trainer = performer(s)
        second = add_branch(s)
        offer(s, trainer, second)
        shift(s, trainer)
        shift(s, trainer, %{}, second)
        first_request = selection(s, moment(s, ~T[10:00:00]), trainer)
        {trainer, second, first_request, %{first_request | branch_id: second.id}}
      end)

    results =
      race([
        fn -> Bookings.book(s.owner.id, s.org.id, "a", s.customer.id, [first_request]) end,
        fn -> Bookings.book(s.owner.id, s.org.id, "b", s.customer.id, [second_request]) end
      ])

    assert [{:ok, [id]}] = Enum.filter(results, &match?({:ok, [_]}, &1))
    assert [{:error, {:unavailable, [_]}}] = Enum.reject(results, &match?({:ok, [_]}, &1))

    unboxed(fn ->
      booking = Repo.get!(Booking, id)
      occupied = Repo.get!(Occupancy, booking.occupancy_id)
      other_branch = if booking.branch_id == second.id, do: s.branch, else: second

      assert {:error, :unavailable} =
               Occupancy.reserve(other_branch, trainer.id, {occupied.starts_at, occupied.ends_at})
    end)
  end

  test "two waitlist invitees race through the published booking command" do
    s = setup_studio!("race-invite")

    {starts, trainer, links} =
      unboxed(fn ->
        public!(s)
        trainer = performer(s)
        shift(s, trainer)
        assert {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
        assert {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)
        starts = moment(s, ~T[10:00:00])

        params = %{
          branch_id: s.branch.id,
          service_id: s.service.id,
          from_date: s.day,
          to_date: s.day
        }

        links =
          for n <- 1..2 do
            {:ok, customer} =
              Customers.create(s.owner.id, s.org.id, s.branch.id, %{
                name: "Invitee #{n}",
                phone: "+7999123456#{n}"
              })

            {:ok, entry} =
              Waitlist.add(s.owner.id, s.org.id, Map.put(params, :customer_id, customer.id))

            {:ok, link} = Waitlist.invite(s.owner.id, s.org.id, entry.id, trainer.id, starts)
            link
          end

        assert Repo.aggregate(from(b in Booking, where: b.organization_id == ^s.org.id), :count) ==
                 0

        assert Repo.aggregate(from(o in Occupancy, where: o.organization_id == ^s.org.id), :count) ==
                 0

        {starts, trainer, links}
      end)

    commands =
      for {link, n} <- Enum.with_index(links, 1) do
        invite =
          link |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("invite")

        fn ->
          assert {:ok, %{invitation: slot}} =
                   PublicBooking.form(s.org.slug, "page", nil, %{}, invite)

          assert slot["performer_id"] == trainer.id
          assert DateTime.compare(slot["starts_at"], starts) == :eq

          PublicBooking.book(s.org.slug, nil, "invite-#{n}", %{
            "name" => "Invitee #{n}",
            "phone" => "+7999123456#{n}",
            "requests" => [Map.put(slot, "starts_at", DateTime.to_iso8601(slot["starts_at"]))]
          })
        end
      end

    results = race(commands)
    assert [{:ok, [_]}] = Enum.filter(results, &match?({:ok, [_]}, &1))
    assert [{:error, {:unavailable, [_]}}] = Enum.reject(results, &match?({:ok, [_]}, &1))
  end

  test "simultaneous comment edits commit a single revision and event" do
    s = setup_studio!("race-admin-comment")

    id =
      unboxed(fn ->
        trainer = performer(s)
        shift(s, trainer)

        {:ok, [id]} =
          Bookings.book(s.owner.id, s.org.id, "visit", s.customer.id, [
            selection(s, moment(s, ~T[10:00:00]), trainer)
          ])

        id
      end)

    org = s.org.id
    actor = s.owner.id
    alias Ritmica.Scheduling.Visit

    results =
      race([
        fn -> Visit.change_comment(actor, org, id, 1, "first", "First") end,
        fn -> Visit.change_comment(actor, org, id, 1, "second", "Second") end
      ])

    assert [{:ok, %{"revision" => 2}}] = Enum.filter(results, &match?({:ok, _}, &1))

    assert [{:error, {:stale, %{"revision" => 2}}}] =
             Enum.filter(results, &match?({:error, _}, &1))

    unboxed(fn ->
      assert Repo.aggregate(
               from(e in Event, where: e.booking_id == ^id and e.kind == :comment_changed),
               :count
             ) == 1
    end)
  end

  defp setup_studio!(slug) do
    s = unboxed(fn -> studio(slug) end)
    on_exit(fn -> unboxed(fn -> clean_up(s) end) end)
    s
  end

  defp race(commands) do
    owner = self()

    tasks =
      Enum.map(commands, fn command ->
        Task.async(fn ->
          unboxed(fn ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(owner, {:ready, self(), backend})
            assert_receive :go, 5_000
            command.()
          end)
        end)
      end)

    backends =
      for %{pid: pid} <- tasks do
        assert_receive {:ready, ^pid, backend}, 5_000
        backend
      end

    assert length(Enum.uniq(backends)) == length(commands)

    Enum.each(tasks, &send(&1.pid, :go))
    Task.await_many(tasks, 10_000)
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp clean_up(s) do
    organization_id = s.org.id

    entries =
      from(e in Waitlist.Entry, where: e.organization_id == ^organization_id, select: e.id)

    Repo.delete_all(from(i in Waitlist.Invitation, where: i.entry_id in subquery(entries)))

    for schema <- [Waitlist.Entry, Publication.Page, Publication.Version] do
      Repo.delete_all(from(row in schema, where: row.organization_id == ^organization_id))
    end

    projections =
      from(p in Projection, where: p.organization_id == ^organization_id, select: p.id)

    Repo.delete_all(
      from(j in Oban.Job,
        where:
          j.worker == ^inspect(Projection) and
            fragment("(?->>'id')::bigint", j.args) in subquery(projections)
      )
    )

    for table <-
          ~w(notes booking_events booking_commands bookings class_sessions class_series performer_occupancies availability_days schedule_rules customer_consents customers offerings services service_categories performer_branches performers audit_events invitation_branches membership_branches invitations memberships branches) do
      Repo.delete_all(from(row in table, where: row.organization_id == ^s.org.id))
    end

    Repo.delete!(s.org)
    Repo.delete!(s.owner)
    Repo.delete!(s.operator)
  end
end
