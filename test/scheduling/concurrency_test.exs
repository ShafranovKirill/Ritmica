defmodule Ritmica.SchedulingConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures, only: [add_branch: 1]

  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Bookings, Customers, Publication, PublicBooking, Repo, SiteAddresses, Waitlist}
  alias Ritmica.Scheduling.{Booking, BookingEditor, Event, Groups, Occupancy, Projection, Session}

  alias Ritmica.Scheduling.{AvailabilityBuild, AvailabilityScope, AvailabilityRecovery}

  test "concurrent first saves create one page without a primary form" do
    s = setup_studio!("location-race")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id

    page =
      unboxed(fn ->
        public!(s)
        {:ok, address} = SiteAddresses.claim(s.operator.id, org, :subdomain, s.org.slug)
        {:ok, _} = SiteAddresses.verify(s.operator.id, org, address.id)
        {:ok, _} = SiteAddresses.set_primary(s.operator.id, org, address.id)
        {:ok, page} = Publication.location_page(actor, org, branch)
        page
      end)

    results =
      race(
        for name <- ["Курсы", "Занятия"] do
          fn ->
            Publication.save_location_page(actor, org, branch, page.stamp, %{"services" => name})
          end
        end
      )

    assert [{:error, :stale}, {:ok, saved}] = Enum.sort(results)

    unboxed(fn ->
      assert {:ok, [%{primary: false}]} = Publication.list_forms(actor, org)
      assert {:ok, ^saved} = Publication.location_page(actor, org, branch)
    end)
  end

  test "a booking commits while the old calculation is paused, new completion wins" do
    s = setup_studio!("build-race")
    org = s.org.id
    b = s.branch.id

    p =
      unboxed(fn ->
        p = performer(s)
        shift(s, p)
        {:ok, _} = Projection.register_day(org, b, p.id, s.day)

        Repo.update_all(from(d in Projection, where: d.organization_id == ^org),
          set: [revision: 42]
        )

        p
      end)

    parent = self()

    old =
      Task.async(fn ->
        unboxed(fn ->
          AvailabilityScope.rebuild(org, b, fn
            :calculated ->
              send(parent, :ready)
              assert_receive :continue, 5000
              :ok

            _ ->
              :ok
          end)
        end)
      end)

    assert_receive :ready, 5000

    unboxed(fn ->
      assert {:ok, :busy} = AvailabilityScope.rebuild(org, b)

      {:ok, [id]} =
        Bookings.book(s.owner.id, org, "during", s.customer.id, [
          selection(s, moment(s, ~T[10:00:00]), p)
        ])

      visit = Repo.get!(Booking, id)
      assert {:ok, 1} = AvailabilityScope.rebuild(org, b)
      send(old.pid, :continue)
      assert {:ok, 0} = Task.await(old)
      row = Repo.get_by!(AvailabilityBuild, organization_id: org)
      assert row.built_revision == 43 and is_nil(row.pending_since)
      assert length(row.free) == 2
      assert visit == Repo.get!(Booking, id)
    end)
  end

  test "lost signals and worker termination at every boundary recover without editing days" do
    s = setup_studio!("build-crash")
    org = s.org.id
    b = s.branch.id
    p = unboxed(fn -> performer(s) end)

    for {phase, i} <- Enum.with_index([:claimed, :calculated, :published]) do
      date = Date.add(s.day, 100 + i)
      unboxed(fn -> {:ok, _} = Projection.register_day(org, b, p.id, date) end)

      {pid, ref} =
        spawn_monitor(fn ->
          unboxed(fn ->
            AvailabilityScope.rebuild(
              org,
              b,
              fn
                ^phase -> exit(:stopped)
                _ -> :ok
              end,
              if(phase == :published, do: 30, else: 0)
            )
          end)
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, :stopped}, 5000

      unboxed(fn ->
        jobs =
          from(j in Oban.Job,
            where:
              j.queue == "availability" and
                fragment("?->>'organization_id'", j.args) == ^to_string(org)
          )

        Repo.delete_all(jobs)
        {:ok, oldest} = AvailabilityRecovery.recover(org)

        if phase != :published do
          assert oldest ==
                   Repo.get_by!(AvailabilityBuild, organization_id: org, day: date).pending_since

          assert :ok = AvailabilityScope.perform(Repo.one!(jobs))
        else
          assert is_nil(oldest)
          refute Repo.exists?(jobs)
        end

        row = Repo.get_by!(AvailabilityBuild, organization_id: org, day: date)
        assert row.free == [] and row.generation == row.built_generation
        assert {:ok, {_, []}} = AvailabilityScope.rebuild(org, b)
        assert row == Repo.reload!(row)
      end)
    end
  end

  if System.get_env("REBUILD_PEER") == "1" do
    test "another BEAM can serve a small organization while a large claim is in flight" do
      big = setup_studio!("large-rebuild")
      small = setup_studio!("small-rebuild")

      {:ok, peer, _} =
        :peer.start(%{
          connection: :standard_io,
          args: [~c"+S", ~c"2", ~c"-pa" | :code.get_path()]
        })

      on_exit(fn -> if Process.alive?(peer), do: :peer.stop(peer) end)

      for app <- [:ritmica, :elixir, :tzdata, :phoenix, :logger] do
        :ok =
          :peer.call(peer, Application, :put_all_env, [
            [{app, Application.get_all_env(app)}],
            [persistent: true]
          ])
      end

      assert {:ok, _} = :peer.call(peer, Application, :ensure_all_started, [:ritmica], 15000)
      run = fn s -> :peer.call(peer, AvailabilityScope, :rebuild, [s.org.id, s.branch.id]) end

      unboxed(fn ->
        for {s, n} <- [{big, 108}, {small, 1}] do
          p = performer(s)

          for offset <- 1..n,
              do: Projection.register_day(s.org.id, s.branch.id, p.id, Date.add(s.day, offset))
        end

        assert {:ok, 1} =
                 AvailabilityScope.rebuild(big.org.id, big.branch.id, fn
                   :claimed ->
                     assert {:ok, :busy} = run.(big)
                     assert {:ok, 1} = run.(small)
                     :ok

                   _ ->
                     :ok
                 end)

        {time, _} =
          :timer.tc(fn ->
            for _ <- 1..107, do: assert({:ok, 1} = run.(big))
          end)

        IO.puts("107 rebuilds on peer in #{time} us")
        assert {:ok, nil} = AvailabilityRecovery.recover(big.org.id)
      end)
    end
  end

  @endpoint RitmicaWeb.Endpoint
  test "committed schedule changes reach windows and open visits, rollback stays silent" do
    import Phoenix.ConnTest, only: [get: 2]
    import Phoenix.LiveViewTest
    s = setup_studio!("journal-notify")
    org = s.org.id

    {trainer, other, neighbor} =
      unboxed(fn ->
        p = performer(s)
        shift(s, p)

        {:ok, [id]} =
          Bookings.book(s.owner.id, org, "neighbor", s.customer.id, [
            selection(s, moment(s, ~T[14:00:00]), p)
          ])

        {p, add_branch(s), Repo.get!(Booking, id)}
      end)

    # Window reads take performer locks. Both connections need real transaction boundaries.
    owner = Sandbox.start_owner!(Repo, sandbox: false)
    on_exit(fn -> Sandbox.stop_owner(owner) end)

    session = fn ->
      token = Ritmica.Workplace.random_token()

      row =
        Repo.insert!(%Ritmica.Workplace.Session{
          digest: :crypto.hash(:sha256, token),
          account_id: s.owner.id,
          purpose: "staff",
          expires_at: DateTime.add(DateTime.utc_now(), 3600)
        })

      on_exit(fn -> unboxed(fn -> Repo.delete!(row) end) end)
      Plug.Test.init_test_session(Phoenix.ConnTest.build_conn(), %{"workplace_staff" => token})
    end

    conn = session.()
    write = fn fun -> Task.async(fn -> unboxed(fun) end) |> Task.await() end

    path = fn b ->
      "/panel/companies/#{org}/locations/#{b}/journal?mode=windows&day=#{s.day}&window_service=#{s.service.id}"
    end

    {:ok, windows, _} = live(conn, path.(s.branch.id))
    render_patch(windows, path.(other.id))
    render_patch(windows, path.(s.branch.id))
    assert has_element?(windows, ".window-starts span", "10:00")
    :ok = Oban.Notifier.listen(:journal_schedule)

    # Count journal card reads, excluding the availability checks for each performer.
    handler = {__MODULE__, :window_refresh}

    :ok =
      :telemetry.attach(
        handler,
        [:ritmica, :repo, :query],
        fn _, _, meta, {view, test} ->
          if self() == view && meta[:source] == "bookings" && meta.query =~ ~s("customers"),
            do: send(test, :window_refresh)
        end,
        {windows.pid, self()}
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    old_branch = other.id

    {:ok, _} =
      write.(fn -> Ritmica.Audit.record(s.owner.id, org, "schedule.changed", nil, old_branch) end)

    assert_receive {:notification, :journal_schedule, %{"org" => ^org, "branch" => ^old_branch}},
                   2000

    refute_receive :window_refresh, 100

    {:ok, [id]} =
      write.(fn ->
        Bookings.book(s.owner.id, org, "first", s.customer.id, [
          selection(s, moment(s, ~T[10:00:00]), trainer)
        ])
      end)

    assert_receive {:notification, :journal_schedule, %{"org" => ^org}}, 2000
    refute_receive {:notification, :journal_schedule, %{"org" => ^org}}, 100
    refute has_element?(windows, ".window-starts span", "10:00")
    assert_receive :window_refresh
    refute_receive :window_refresh, 100
    visit = "/panel/companies/#{org}/visits/#{id}?day=#{s.day}"
    {:ok, first, _} = live(conn, visit)
    {:ok, second, _} = live(session.(), visit)
    render_change(element(first, "#visit-comment-#{id}"), %{"comment" => "Черновик"})
    render_click(element(first, "#visit-actions-#{id} [phx-value-mode=move]"))
    cancel = fn -> Bookings.cancel(s.owner.id, org, "cancel", id, "cancel") end

    assert {:error, :rollback} =
             write.(fn ->
               Repo.transact(fn ->
                 assert {:ok, [^id]} = cancel.()
                 {:error, :rollback}
               end)
             end)

    refute_receive {:notification, :journal_schedule, %{"org" => ^org}}, 150
    assert has_element?(first, "#visit-sheet [data-status=waiting]")
    RitmicaWeb.JournalRelay.switch(nil, org)
    assert {:ok, [^id]} = write.(fn -> cancel.() end)
    assert_receive {:notification, :journal_schedule, %{"org" => ^org}}, 2000

    assert_receive {:journal_batch, ^org, _, _, [%{"kind" => "occupancy"} | _]}, 2000

    for v <- [first, second] do
      assert has_element?(v, "#visit-sheet [data-status=cancelled]", "Отменён")
      refute has_element?(v, "#visit-actions-#{id} form")
      refute has_element?(v, "#visit-actions-#{id} [phx-value-mode=cancel]")
      refute has_element?(v, "[data-save-comment]")
    end

    assert has_element?(first, "[data-closed-draft]", "Черновик")
    assert has_element?(windows, ".window-starts span", "10:00")
    assert Repo.reload!(neighbor) == neighbor
  end

  test "only one organization can reserve a platform host regardless of case" do
    first = setup_studio!("race-address-first")
    second = setup_studio!("race-address-second")

    unboxed(fn ->
      public!(first)
      public!(second)
    end)

    commands =
      for {studio, name} <- [{first, "Race-Address"}, {second, "race-address"}] do
        fn -> SiteAddresses.claim(studio.operator.id, studio.org.id, :subdomain, name) end
      end

    results = race(commands)
    assert [{:ok, winner}] = Enum.filter(results, &match?({:ok, _}, &1))
    assert {:error, :address_unavailable} in results
    assert winner.host == "race-address.ritmica.local"

    index = Enum.find_index(results, &match?({:ok, _}, &1))
    assert {:ok, ^winner} = unboxed(Enum.at(commands, index))
  end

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

  test "a bundle of group seats competes atomically on the published form" do
    s = setup_studio!("race-group-seats")

    {form, request} =
      unboxed(fn ->
        public!(s)

        {:ok, _} =
          Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [
            :online_booking,
            :group_classes
          ])

        trainer = performer(s)
        shift(s, trainer)
        %{sessions: [session]} = series(s, trainer, [moment(s, ~T[10:00:00])], 2)
        {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
        {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

        {:ok, page} =
          Publication.create_form(s.owner.id, s.org.id, %{
            "name" => "Groups",
            "slug" => "groups",
            "type" => "custom"
          })

        conditional =
          Map.merge(Ritmica.Publication.ConditionalPaths.defaults(), %{
            "kind" => "group",
            "max_seats" => 2
          })

        {:ok, draft} =
          Publication.save_draft(
            s.owner.id,
            s.org.id,
            page.id,
            %{"conditional" => conditional},
            page.revision
          )

        {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.id, draft.revision, nil)

        {:ok, _} =
          Publication.publish(s.operator.id, s.org.id, page.id, draft.revision, "race-groups")

        {{s.org.slug, {:slug, "groups"}, nil},
         %{"branch_id" => s.branch.id, "session_id" => session.id, "seats" => 2}}
      end)

    commands =
      for index <- [1, 2] do
        fn ->
          PublicBooking.book(form, nil, "request-#{index}", %{
            "name" => "Guest",
            "phone" => "+7999123456#{index}",
            "requests" => [request]
          })
        end
      end

    results = race(commands)
    assert [{:ok, [id]}] = Enum.filter(results, &match?({:ok, [_]}, &1))

    assert [{:error, {:unavailable, [%{seats: 2}]}}] =
             Enum.reject(results, &match?({:ok, [_]}, &1))

    assert %Booking{seats: 2, price_minor: 300_000} = unboxed(fn -> Repo.get!(Booking, id) end)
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

  test "two clients choosing the same managed Master interval commit one booking and event" do
    s = setup_studio!("race-master", :master)

    req =
      unboxed(fn ->
        trainer = performer(s)
        public!(s)
        profile = Repo.get!(Ritmica.Organizations.OwnerSetup, s.org.id)

        Repo.update!(
          Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
        )

        row = %{
          performer_id: trainer.id,
          kind: :open,
          starts_at: moment(s, ~T[10:00:00]),
          ends_at: moment(s, ~T[12:00:00]),
          service_ids: [s.service.id]
        }

        {:ok, plan} = Ritmica.Scheduling.Windows.preview(s.owner.id, s.org.id, s.branch.id, [row])

        {:ok, [_]} =
          Ritmica.Scheduling.Windows.apply(s.owner.id, s.org.id, s.branch.id, [row], plan, "open")

        selection(s, moment(s, ~T[10:15:00]), trainer)
      end)

    commands = [
      fn -> Bookings.book(s.owner.id, s.org.id, "first", s.customer.id, [req]) end,
      fn ->
        Bookings.public_book(s.org.slug, "second", %{name: "Guest", phone: "+79991234569"}, [req])
      end
    ]

    results = race(commands)

    assert [{{:ok, [id]}, winner}] =
             results |> Enum.with_index() |> Enum.filter(&match?({{:ok, [_]}, _}, &1))

    assert {:error, {:unavailable, [^req]}} = Enum.at(results, 1 - winner)
    assert {:ok, [^id]} = unboxed(Enum.at(commands, winner))

    assert unboxed(fn ->
             Repo.aggregate(from(e in Event, where: e.organization_id == ^s.org.id), :count)
           end) == 1
  end

  test "two waitlist invitees race through the published booking command" do
    s = setup_studio!("race-invite")

    {starts, trainer, links} =
      unboxed(fn ->
        public!(s)
        trainer = performer(s)
        shift(s, trainer)
        assert {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{"form_type" => nil})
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
            "phone" => "+7999123457#{n}",
            "requests" => [Map.put(slot, "starts_at", DateTime.to_iso8601(slot["starts_at"]))]
          })
        end
      end

    results = race(commands)
    assert [{:ok, [_]}] = Enum.filter(results, &match?({:ok, [_]}, &1))
    assert [{:error, {:unavailable, [_]}}] = Enum.reject(results, &match?({:ok, [_]}, &1))
  end

  test "journal and online booking compete for the same personal window" do
    s = setup_studio!("race-personal-window")

    {session, request} =
      unboxed(fn ->
        Ritmica.Organizations.OwnerSetup
        |> Repo.get!(s.org.id)
        |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
        |> Repo.update!()

        public!(s)
        p = performer(s)
        shift(s, p)
        start = moment(s, ~T[10:00:00])

        assert {:ok, [series]} =
                 Groups.create(
                   s.owner.id,
                   s.org.id,
                   s.branch.id,
                   s.service.id,
                   %{
                     name: "Персональное окно",
                     kind: :personal,
                     sessions: [%{starts_at: start, performer_id: p.id, capacity: 1}]
                   },
                   "create-personal-window"
                 )

        {Repo.get_by!(Session, series_id: series), selection(s, start, p)}
      end)

    results =
      race([
        fn ->
          BookingEditor.create(s.owner.id, s.org.id, "journal-book", s.customer.id, [request])
        end,
        fn ->
          Bookings.public_book(
            s.org.slug,
            "online-book",
            %{name: "Online customer", phone: "+79991234561"},
            [request]
          )
        end
      ])

    assert [{:ok, [id]}] = Enum.filter(results, &match?({:ok, [_]}, &1))
    assert [{:error, {:unavailable, [_]}}] = Enum.reject(results, &match?({:ok, [_]}, &1))

    unboxed(fn ->
      booking = Repo.get!(Booking, id)
      assert booking.session_id == session.id
      assert booking.starts_at == session.starts_at

      assert Repo.one(from(b in Booking, where: b.session_id == ^session.id, select: count(b.id))) ==
               1

      assert Repo.one(
               from(o in Occupancy, where: o.organization_id == ^s.org.id, select: count(o.id))
             ) == 1
    end)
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

  test "only one guest on the location page takes the last start" do
    s = setup_studio!("race-location")

    {_, form, payload} =
      unboxed(fn ->
        public!(s)
        trainer = performer(s)
        shift(s, trainer)
        location_checkout(s, trainer)
      end)

    assert_single_winner(s, form, payload)
  end

  test "a classic quote races on one exact performer and its winner replays" do
    s = setup_studio!("race-classic")

    {form, payload} =
      unboxed(fn ->
        public!(s)
        trainer = performer(s)
        alternate = performer(s, "Alternate")
        shift(s, trainer)
        shift(s, alternate)
        {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
        {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

        {:ok, page} =
          Publication.create_form(s.owner.id, s.org.id, %{
            "name" => "Классика",
            "slug" => "classic",
            "type" => "classic"
          })

        {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.id, 1, nil)
        {:ok, _} = Publication.publish(s.operator.id, s.org.id, page.id, 1, "classic", nil)
        form = {s.org.slug, {:slug, "classic"}, nil}

        {:ok, %{options: [quote]}} =
          PublicBooking.availability(form, %{
            "view" => "time",
            "week_start" => Date.to_iso8601(s.day),
            "date" => Date.to_iso8601(s.day),
            "starts_at" => DateTime.to_iso8601(moment(s, ~T[10:00:00])),
            "branch_id" => s.branch.id,
            "service_id" => s.service.id,
            "performer_id" => trainer.id
          })

        request = %{
          "branch_id" => s.branch.id,
          "service_id" => s.service.id,
          "performer_id" => trainer.id,
          "starts_at" => DateTime.to_iso8601(quote.starts_at),
          "offer_token" => quote.offer_token
        }

        {form, %{"name" => "Гость", "phone" => "+79991234569", "requests" => [request]}}
      end)

    assert_single_winner(s, form, payload)
  end

  defp assert_single_winner(s, form, payload) do
    commands =
      for {key, phone} <- [{"first", "+79991234569"}, {"second", "+79991234568"}],
          do: fn -> PublicBooking.book(form, nil, key, %{payload | "phone" => phone}) end

    results = race(commands)
    assert [{:ok, [id]}] = Enum.filter(results, &match?({:ok, [_]}, &1))
    assert [{:error, {:unavailable, [_]}}] = Enum.reject(results, &match?({:ok, [_]}, &1))
    winner = Enum.find_index(results, &match?({:ok, [_]}, &1))
    assert {:ok, [^id]} = unboxed(Enum.at(commands, winner))

    unboxed(fn ->
      assert Repo.aggregate(from(b in Booking, where: b.organization_id == ^s.org.id), :count) ==
               1
    end)
  end

  test "simultaneous cold week reads build one set of projections across connections" do
    s = setup_studio!("race-classic-read")

    trainer =
      unboxed(fn ->
        trainer = performer(s)
        shift(s, trainer)
        trainer
      end)

    owner = self()
    handler = {__MODULE__, :cold_week}

    :ok =
      :telemetry.attach(
        handler,
        [:ritmica, :scheduling, :projection_rebuild],
        fn _, measurements, _, target -> send(target, {:rebuild, measurements.days}) end,
        owner
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    read = fn ->
      Repo.transact(fn ->
        Ritmica.Scheduling.BookingWeek.read(
          s.org.id,
          s.branch.id,
          s.service.id,
          trainer.id,
          s.day,
          s.day,
          nil
        )
      end)
    end

    assert [{:ok, %{times: [_ | _]} = week}, {:ok, another}] = race([read, read])
    assert week == another
    assert_received {:rebuild, 9}
    refute_received {:rebuild, _}

    writer =
      Task.async(fn ->
        unboxed(fn ->
          Repo.transact(fn ->
            Ritmica.Scheduling.Scope.lock_performers(s.org.id, [trainer.id], :write)
            send(owner, :performer_locked)
            assert_receive :unlock, 5_000
            {:ok, :unlocked}
          end)
        end)
      end)

    assert_receive :performer_locked, 5_000

    try do
      assert {:ok, ^week} =
               unboxed(fn ->
                 Repo.transact(fn ->
                   Repo.query!("SET LOCAL lock_timeout = '100ms'")
                   read.()
                 end)
               end)
    after
      send(writer.pid, :unlock)
      Task.await(writer)
    end
  end

  test "independent trainers racing for the final shared space seat serialize and retry safely" do
    s = setup_studio!("race-space")

    commands =
      unboxed(fn ->
        shared_space!(s, 1)

        for name <- ["A", "B"] do
          p = performer(s, name)
          shift(s, p)
          req = selection(s, moment(s, ~T[11:00:00]), p)
          fn -> Bookings.book(s.owner.id, s.org.id, "space-" <> name, s.customer.id, [req]) end
        end
      end)

    results = race(commands)

    assert [{{:ok, [id]}, winner}] =
             Enum.with_index(results) |> Enum.filter(&match?({{:ok, [_]}, _}, &1))

    assert {:error, {:space, _}} = Enum.at(results, 1 - winner)
    assert {:ok, [^id]} = unboxed(Enum.at(commands, winner))

    assert [^id] =
             unboxed(fn ->
               Repo.all(from(b in Booking, where: b.organization_id == ^s.org.id, select: b.id))
             end)
  end

  test "registration and booking serialize in both commit orders" do
    for first <- [:register, :book] do
      s = setup_studio!("registration-#{first}")

      p =
        unboxed(fn ->
          p = performer(s)
          shift(s, p)
          p
        end)

      register = fn -> Projection.register_day(s.org.id, s.branch.id, p.id, s.day) end

      book = fn ->
        Bookings.book(s.owner.id, s.org.id, "first", s.customer.id, [
          selection(s, moment(s, ~T[10:00:00]), p)
        ])
      end

      {a, b} = if first == :register, do: {register, book}, else: {book, register}
      parent = self()

      writer =
        Task.async(fn ->
          unboxed(fn ->
            Repo.transact(fn ->
              assert {:ok, _} = a.()
              send(parent, :locked)
              assert_receive {:waiter, pid}, 5000

              assert Enum.any?(1..200, fn _ ->
                       if Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows ==
                            [[true]] do
                         true
                       else
                         Process.sleep(10)
                         false
                       end
                     end)

              {:ok, :done}
            end)
          end)
        end)

      assert_receive :locked, 5000

      waiter =
        Task.async(fn ->
          unboxed(fn ->
            %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
            send(writer.pid, {:waiter, pid})
            b.()
          end)
        end)

      assert {:ok, :done} = Task.await(writer)
      assert {:ok, _} = Task.await(waiter)

      unboxed(fn ->
        row = Repo.get_by!(Projection, organization_id: s.org.id, day: s.day)
        assert row.pending_since && row.generation
        assert row.revision == if(first == :register, do: 2, else: 1)
        assert Repo.get_by!(Occupancy, organization_id: s.org.id).active

        assert {:ok, %{slots: slots}} =
                 Ritmica.Scheduling.availability(
                   s.owner.id,
                   s.org.id,
                   s.branch.id,
                   s.service.id,
                   s.day
                 )

        refute Enum.any?(slots, &(&1.starts_at == moment(s, ~T[10:00:00])))
      end)
    end
  end

  test "rollback removes the registration, all parent versions and the queue signal" do
    s = setup_studio!("registration-rollback")

    unboxed(fn ->
      p = performer(s)

      assert {:error, :abort} =
               Repo.transact(fn ->
                 {:ok, _} = Projection.register_day(s.org.id, s.branch.id, p.id, s.day)
                 {:error, :abort}
               end)

      refute Repo.exists?(from(d in Projection, where: d.organization_id == ^s.org.id))
      refute Repo.exists?(from(a in "availability_scopes", where: a.organization_id == ^s.org.id))

      refute Repo.exists?(
               from(j in Oban.Job,
                 where:
                   j.queue == "availability" and
                     fragment("?->>'organization_id'", j.args) == ^to_string(s.org.id)
               )
             )
    end)
  end

  test "aborted booking rolls back the physical interval, day and queue signal" do
    s = setup_studio!("booking-rollback")

    unboxed(fn ->
      p = performer(s)
      shift(s, p)

      row =
        Repo.insert!(%Projection{
          organization_id: s.org.id,
          branch_id: s.branch.id,
          performer_id: p.id,
          day: s.day
        })

      jobs =
        from(j in Oban.Job,
          where:
            j.queue == "availability" and
              fragment("?->>'organization_id'", j.args) == ^to_string(s.org.id)
        )

      Repo.delete_all(jobs)

      assert {:error, :abort} =
               Repo.transact(fn ->
                 assert {:ok, [_]} =
                          Bookings.book(s.owner.id, s.org.id, "rollback", s.customer.id, [
                            selection(s, moment(s, ~T[10:00:00]), p)
                          ])

                 assert Repo.reload!(row).revision == row.revision + 1
                 assert Repo.exists?(jobs)
                 {:error, :abort}
               end)

      assert Repo.reload!(row).revision == row.revision
      refute Repo.reload!(row).pending_since
      refute Repo.exists?(jobs)
      refute Repo.exists?(from(o in Occupancy, where: o.organization_id == ^s.org.id))
    end)
  end

  test "opposite moves lock both locations, performers and registered days in stable order" do
    s = setup_studio!("opposite-moves")

    moves =
      unboxed(fn ->
        second = add_branch(s)
        a = performer(s)
        b = performer(s, "Other")

        for p <- [b, a] do
          offer(s, p, second)
          shift(s, p)
          shift(s, p, %{}, second)

          for branch <- [second, s.branch] do
            Repo.insert!(%Projection{
              organization_id: s.org.id,
              branch_id: branch.id,
              performer_id: p.id,
              day: s.day
            })
          end
        end

        for {from, p, to, q, time} <- [
              {s.branch, a, second, b, ~T[10:00:00]},
              {second, b, s.branch, a, ~T[14:00:00]}
            ] do
          request = %{selection(s, moment(s, time), p) | branch_id: from.id}

          {:ok, [id]} =
            Bookings.book(s.owner.id, s.org.id, "initial-#{p.id}", s.customer.id, [request])

          booking = Repo.get!(Booking, id)
          target = %{request | branch_id: to.id, performer_id: q.id}

          fn ->
            Bookings.staff_reschedule(
              s.owner.id,
              s.org.id,
              "move-#{p.id}",
              id,
              booking.revision,
              target
            )
          end
        end
      end)

    assert [{:ok, [_]}, {:ok, [_]}] = race(moves)
  end

  test "a move racing a temporary closure commits exactly one change" do
    s = setup_studio!("race-space-closure")

    {booking, request} =
      unboxed(fn ->
        p = performer(s)
        shift(s, p)
        request = selection(s, moment(s, ~T[10:00:00]), p)
        {:ok, [id]} = Bookings.book(s.owner.id, s.org.id, "initial", s.customer.id, [request])
        {Repo.get!(Booking, id), %{request | starts_at: moment(s, ~T[13:00:00])}}
      end)

    closure = %{starts_at: "#{s.day}T12:50", ends_at: "#{s.day}T13:15"}

    [move, close] =
      race([
        fn ->
          Bookings.staff_reschedule(
            s.owner.id,
            s.org.id,
            "move",
            booking.id,
            booking.revision,
            request
          )
        end,
        fn ->
          Ritmica.Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
            spaces: [%{id: booking.space_id, closures: [closure]}]
          })
        end
      ])

    unboxed(fn ->
      case {move, close} do
        {{:ok, [new_id]}, {:error, {:space, 0, _}}} ->
          assert Repo.get!(Booking, new_id).starts_at == request.starts_at
          assert Repo.reload!(booking).status == :cancelled

        {{:error, {:space, message}}, {:ok, _}} ->
          assert message =~ "закрыт"
          assert Repo.reload!(booking).status == :confirmed
          assert Repo.get!(Occupancy, booking.occupancy_id).active
      end
    end)
  end

  test "two confirmed bookings in a new branch serialize the customer link" do
    s = setup_studio!("customer-link-race")
    u = s.owner.id
    org = s.org.id

    {east, p, candidate} =
      unboxed(fn ->
        east = %{s | branch: add_branch(s)}
        p = performer(east)
        shift(east, p)
        {:ok, [match]} = Customers.candidates(u, org, east.branch.id, {:phone, s.customer.phone})
        {east, p, match}
      end)

    commands =
      for hour <- [10, 12] do
        fn ->
          Customers.with_selection(u, org, east.branch.id, candidate, fn id ->
            Bookings.book(u, org, "new-branch-#{hour}", id, [
              selection(east, moment(east, Time.new!(hour, 0, 0)), p)
            ])
          end)
        end
      end

    assert [{:ok, [first]}, {:ok, [second]}] = race(commands)

    unboxed(fn ->
      assert {:ok, %{rows: [local]}} = Customers.search(u, org, east.branch.id, {:name, ""})
      assert local.person_id == s.customer.id
      assert Enum.all?([first, second], &(Repo.get!(Booking, &1).customer_id == local.id))
    end)
  end

  test "concurrent customer creation reserves one normalized phone across locations" do
    s = setup_studio!("race-customer-phone")
    other = unboxed(fn -> add_branch(s) end)

    commands =
      for {branch, phone} <- [{s.branch, "8 (999) 555-12-34"}, {other, "+79995551234"}] do
        fn ->
          Customers.create(s.owner.id, s.org.id, branch.id, %{name: branch.name, phone: phone})
        end
      end

    results = race(commands)
    assert [{:ok, %{phone: "+79995551234"}}] = Enum.filter(results, &match?({:ok, _}, &1))
    assert {:error, :customer_exists} in results
  end

  defp setup_studio!(slug, mode \\ :pro) do
    s = unboxed(fn -> studio(slug, mode) end)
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

    Repo.update_all(
      from(o in Ritmica.Organizations.Organization, where: o.id == ^organization_id),
      set: [primary_form_id: nil]
    )

    Repo.update_all(from(p in Publication.Page, where: p.organization_id == ^organization_id),
      set: [version_id: nil]
    )

    for schema <- [Waitlist.Entry, Publication.Version, Publication.Page] do
      Repo.delete_all(from(row in schema, where: row.organization_id == ^organization_id))
    end

    Repo.delete_all(
      from(j in Oban.Job,
        where:
          j.queue == "availability" and
            fragment("?->>'organization_id'", j.args) == ^to_string(organization_id)
      )
    )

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
          ~w(notes booking_events booking_commands bookings class_sessions class_series performer_occupancies availability_days availability_scopes journal_windows schedule_rules customer_consents customers offerings service_branches services service_categories performer_branches performers audit_events invitation_branches membership_branches invitations memberships branches) do
      Repo.delete_all(from(row in table, where: row.organization_id == ^s.org.id))
    end

    Repo.delete!(s.org)
    Repo.delete!(s.owner)
    Repo.delete!(s.operator)
  end
end
