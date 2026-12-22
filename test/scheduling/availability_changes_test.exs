defmodule Ritmica.AvailabilityChangesTest do
  use Ritmica.DataCase, async: false
  import Ecto.Query
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Bookings, Catalog, Organizations, Undo}
  alias Ritmica.Scheduling.{AvailabilityScope, Booking, Projection}

  for source <- [:public, :studio] do
    @source source
    test "#{source} transfer registers both days exactly once and preserves the earliest pending time" do
      s = fixture(@source)
      p = performer(s)
      shift(s, p)
      next = Date.add(s.day, 7)

      for day <- [s.day, next] do
        assert {:ok, :registered} = Projection.register_day(s.org.id, s.branch.id, p.id, day)
      end

      opts = [prefix: Ecto.get_meta(s.branch, :prefix)]

      rows = fn ->
        Repo.all(
          from(d in Projection, where: d.organization_id == ^s.org.id, order_by: d.day),
          opts
        )
      end

      [a, b] = rows.()
      assert a.generation && b.generation && a.pending_since

      assert {:ok, [id]} =
               Bookings.book(s.owner.id, s.org.id, "one", s.customer.id, [
                 selection(s, moment(s, ~T[10:00:00]), p)
               ])

      assert [2, 1] == Enum.map(rows.(), & &1.revision)
      old = Repo.get!(Booking, id, opts)

      move = fn ->
        Bookings.staff_reschedule(
          s.owner.id,
          s.org.id,
          "transfer",
          id,
          old.revision,
          selection(s, moment(s, ~T[10:00:00], next), p)
        )
      end

      assert {:ok, [replacement]} = move.()
      assert {:ok, [^replacement]} = move.()
      assert [3, 2] == Enum.map(rows.(), & &1.revision)
      assert hd(rows.()).pending_since == a.pending_since
      assert hd(rows.()).generation == a.generation
    end

    test "#{source} one signal covers 108 days, a second edit resets progress and Undo invalidates hours" do
      s = fixture(@source)
      p = performer(s)
      profile = Repo.get!(Organizations.OwnerSetup, s.org.id)

      Repo.update!(
        Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
      )

      opts = [prefix: Ecto.get_meta(s.branch, :prefix)]

      days =
        for i <- 1..108,
            do: %{
              organization_id: s.org.id,
              branch_id: s.branch.id,
              performer_id: p.id,
              day: Date.add(s.day, i)
            }

      Repo.insert_all(Projection, days, opts)

      update = fn attrs ->
        Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, attrs)
      end

      assert {:ok, _} = update.(%{time_zone: "Asia/Yekaterinburg", address: "Street 1"})

      scope =
        Repo.get_by!(AvailabilityScope, [organization_id: s.org.id, branch_id: s.branch.id], opts)

      assert scope.first_day == scope.next_day
      assert Date.diff(scope.last_day, scope.first_day) == 8
      assert signals(s) == 1

      Repo.update!(
        Ecto.Changeset.change(scope,
          next_day: scope.last_day,
          claim: Ecto.UUID.generate(),
          claim_until: DateTime.utc_now()
        )
      )

      hours = %{"from" => "10:00", "to" => "19:00", "days" => ~w(1 2 3 4 5)}

      assert {:ok, %{token: token}} =
               Undo.run(s.owner.id, s.org.id, :branch, s.branch.id, fn ->
                 update.(%{opening_hours: hours})
               end)

      after_hours = Repo.reload!(scope)
      assert after_hours.revision == scope.revision + 1
      assert after_hours.next_day == scope.first_day
      assert is_nil(after_hours.claim)
      assert after_hours.pending_since == scope.pending_since
      assert {:ok, :undone} = Undo.apply(s.owner.id, s.org.id, token)
      assert {:ok, _} = update.(%{description: "Space"})

      assert {:ok, _} =
               Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{duration_minutes: 45})

      offer(s, p, s.branch, %{price_minor: 200_000, public: true})
      assert Repo.reload!(scope).revision == scope.revision + 2
      assert signals(s) == 1

      assert 108 ==
               Repo.aggregate(
                 from(d in Projection,
                   where:
                     d.organization_id == ^s.org.id and d.revision == 1 and
                       is_nil(d.pending_since)
                 ),
                 :count,
                 :id,
                 opts
               )
    end
  end

  test "conversion combines released and reserved spans, cancellation and retry release once" do
    alias Ritmica.Scheduling.BookingReservations
    s = studio()
    p = performer(s)
    shift(s, p)
    request = fn time -> selection(s, moment(s, time), p) end

    {:ok, [parent]} =
      Bookings.book(s.owner.id, s.org.id, "parent", s.customer.id, [request.(~T[10:00:00])])

    {:ok, _} = Projection.register_day(s.org.id, s.branch.id, p.id, s.day)
    day = Repo.get_by!(Projection, organization_id: s.org.id, day: s.day)
    target = request.(~T[12:00:00])

    assert {:ok, [one, two]} =
             BookingReservations.create(s.owner.id, s.org.id, "reserve", parent, [
               target,
               request.(~T[14:00:00])
             ])

    assert Repo.reload!(day).revision == 2

    assert {:ok, [_]} =
             BookingReservations.convert(
               s.owner.id,
               s.org.id,
               s.branch.id,
               one,
               "convert",
               s.customer.id,
               target
             )

    assert Repo.reload!(day).revision == 3

    for _ <- 1..2 do
      assert {:ok, [^two]} =
               Bookings.cancel_reservation(s.owner.id, s.org.id, s.branch.id, two, "release")

      assert Repo.reload!(day).revision == 4
    end
  end

  test "recurrence advances the pair version without rewriting configured days" do
    s = studio()
    p = performer(s)
    profile = Repo.get!(Organizations.OwnerSetup, s.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
    )

    {:ok, _} = Projection.register_day(s.org.id, s.branch.id, p.id, s.day)
    pair = Repo.get_by!(AvailabilityScope, organization_id: s.org.id, performer_id: p.id)
    shift(s, p)
    assert Repo.reload!(pair).revision == pair.revision + 1
    assert Repo.get_by!(Projection, organization_id: s.org.id).revision == 1
    rule(s, p, %{day: s.day, kind: :closed})
    assert Repo.get_by!(Projection, organization_id: s.org.id).revision == 2
  end

  test "public assignment and policy versions ignore prices and remain separate from occupancy" do
    s = studio()
    p = performer(s)
    {:ok, _} = Projection.register_day(s.org.id, s.branch.id, p.id, s.day)

    version = fn ->
      Catalog.week_offers(s.branch, s.service.id, :any, :public)
      |> Ritmica.Scheduling.BookingWeek.offer_version()
    end

    initial = version.()
    assert map_size(initial) == 1
    offer(s, p, s.branch, %{price_minor: 180_000, public: true})
    assert initial == version.()

    {:ok, _} =
      Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
        booking_policy: %{"booking_step_minutes" => 30}
      })

    refute initial == version.()
    offer(s, p, s.branch, %{price_minor: 180_000, public: false})
    assert version.() == %{}
    assert Repo.get_by!(Projection, organization_id: s.org.id).revision == 1
  end

  test "seat allocation and cancellation leave trainer intervals intact" do
    s = studio()
    p = performer(s)
    shift(s, p)
    {:ok, _} = Projection.register_day(s.org.id, s.branch.id, p.id, s.day)
    %{sessions: [session]} = series(s, p, [moment(s, ~T[10:00:00])])
    row = Repo.get_by!(Projection, organization_id: s.org.id, day: s.day)
    assert row.revision == 2

    assert {:ok, [id]} =
             Bookings.book(s.owner.id, s.org.id, "seat", s.customer.id, [
               %{branch_id: s.branch.id, session_id: session.id}
             ])

    assert Repo.reload!(row).revision == row.revision
    assert {:ok, [^id]} = Bookings.cancel(s.owner.id, s.org.id, "free", id, "customer request")
    assert Repo.reload!(row).revision == row.revision
  end

  defp signals(s),
    do:
      Repo.aggregate(
        from(j in Oban.Job,
          where:
            j.queue == "availability" and
              fragment("?->>'organization_id'", j.args) == ^to_string(s.org.id)
        ),
        :count
      )

  defp fixture(:public), do: studio()
  defp fixture(:studio), do: provisioned_studio("changes-studio")
end
