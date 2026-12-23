defmodule Ritmica.ReadProfileTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.ReadProfile
  import Ritmica.WorkplaceFixtures
  alias Ritmica.QueryProbe
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  for mode <- [:pro, :master] do
    @mode mode
    test "published day #{@mode} scales with slots" do
      s = managed(@mode)
      publish(s)
      first = populate(s, 1..1)
      person = %{performer_id: first.person.id}
      {[], _} = day(%{s | day: Date.add(s.day, 1)}, person, :empty)
      {single, n} = day(s, person, :single)
      assert length(single) == 38
      assert Enum.all?(single, &(&1["price_minor"] == 150_000 and &1["duration_minutes"] == 30))
      {^single, all_n} = day(s, %{}, :all_one)
      if @mode == :pro, do: populate(s, 2..12)
      {^single, m} = day(s, person, :selected)
      {all, k} = day(s, %{}, :omitted)
      {^all, j} = day(s, %{performer_id: "any"}, :any)
      assert length(all) == length(single) * if(@mode == :master, do: 1, else: 12)
      assert Enum.filter(all, &(&1["performer_id"] == first.person.id)) == single
      assert Enum.all?([n, all_n, m, k, j], &(&1.sql <= 18))
      assert m.repeated <= n.repeated + 2
      assert max(k.sql, j.sql) <= all_n.sql + 2
      assert max(k.repeated, j.repeated) <= all_n.repeated + 2

      if @mode == :pro and System.get_env("DAY_LOAD") == "1" do
        populate(s, 13..50)
        {^single, selected} = day(s, person, :selected50)
        assert selected.sql <= 18

        for i <- 1..21 do
          {many, stats} = day(s, %{performer_id: "any"}, {:all50, i})
          assert length(many) == 50 * length(single)
          assert stats.sql <= 18
        end
      end
    end
  end

  test "one day and next available day keep a constant query budget for twenty performers" do
    s = managed(:pro)
    publish(s)

    for range <- [1..1, 2..20] do
      populate(s, range)
      {slots, n} = day(s, %{}, {:day, range.last})
      {^slots, m} = day(s, %{search: "next", date: Date.add(s.day, -1)}, {:next, range.last})
      assert length(slots) == 38 * range.last

      {response, grouped} =
        probe({:pro, {:starts, range.last}}, fn ->
          get(build_conn(), path(s, %{view: "starts"}))
        end)

      starts = json_response(response, 200)["data"]["starts"]
      assert length(starts) == 38
      assert Enum.flat_map(starts, & &1["options"]) == slots
      assert grouped.sql <= 18
      assert n.sql <= 18 and m.sql <= 18
    end
  end

  test "nearby and journal share period queries across service policies" do
    s = managed(:pro)
    s = %{s | day: Date.add(s.day, -1)}
    publish(s)
    p = populate(s, 1..1).person
    url = "/public/#{s.org.slug}/f/day/availability?view=nearby&branch_id=#{s.branch.id}"

    counts =
      for {count, steps} <- [{1, []}, {30, List.duplicate(15, 29)}, {35, [10, 20, 25, 30, 45]}] do
        for step <- steps do
          {:ok, service} =
            Ritmica.Catalog.create_service(s.owner.id, s.org.id, %{
              name: "Service #{System.unique_integer([:positive])}",
              category_id: s.service.category_id,
              duration_minutes: 30,
              booking_policy: %{"booking_step_minutes" => step}
            })

          Ritmica.SchedulingFixtures.offer(%{s | service: service}, p, s.branch)
        end

        get(build_conn(), url)
        {:reductions, r} = Process.info(self(), :reductions)
        {resp, ms, queries} = QueryProbe.capture(fn -> get(build_conn(), url) end, self())
        {:reductions, r2} = Process.info(self(), :reductions)
        times = json_response(resp, 200)["data"][to_string(p.id)]
        assert length(times) == 3

        {{:ok, slots}, jms, jq} =
          QueryProbe.capture(
            fn ->
              Ritmica.Scheduling.Windows.slots(
                s.owner.id,
                s.org.id,
                s.branch.id,
                nil,
                [p.id],
                Date.range(s.day, s.day),
                nil
              )
            end,
            self()
          )

        assert length(Enum.uniq_by(slots, & &1.service_id)) == count
        assert length(slots) > 3 * count
        assert length(jq) <= 15
        by_start = Enum.group_by(slots, &DateTime.to_iso8601(&1.starts_at))
        assert times == by_start |> Map.keys() |> Enum.sort() |> Enum.take(3)

        read = fn view, params ->
          query =
            URI.encode_query(
              Map.merge(
                %{view: view, branch_id: s.branch.id, date: s.day, week_start: s.day},
                params
              )
            )

          json_response(
            get(build_conn(), "/public/#{s.org.slug}/f/day/availability?" <> query),
            200
          )["data"]
        end

        week = read.("week", %{})

        assert Map.new(week["times"], &{&1["starts_at"], &1["count"]}) ==
                 Map.new(by_start, fn {at, entries} -> {at, length(entries)} end)

        for view <- ["time", "matches"] do
          options = read.(view, %{starts_at: hd(times)})["options"]

          assert Enum.sort(Enum.map(options, & &1["service_id"])) ==
                   Enum.sort(Enum.map(by_start[hd(times)], & &1.service_id))
        end

        if System.get_env("PROFILE"),
          do:
            IO.inspect(
              {count, length(queries), ms, r2 - r, Enum.sum_by(queries, & &1.rows),
               byte_size(resp.resp_body), length(jq), jms, length(slots)}
            )

        {length(queries), length(jq)}
      end

    assert [{n, _}] = Enum.uniq(counts)
    assert n <= 25
  end

  defp day(s, filter, label) do
    {response, n} = probe({s.org.mode, label}, fn -> get(build_conn(), path(s, filter)) end)
    %{"slots" => slots, "sessions" => []} = json_response(response, 200)["data"]

    {slots, n}
  end

  @tag timeout: 300_000
  test "journal growth and tab actions" do
    s = managed(:pro)
    o = s.org.id
    root = "/panel/companies/#{o}/locations/#{s.branch.id}"
    url = root <> "/journal?day=#{s.day}"
    conn = staff_conn(s.owner, "profile@example.test")
    open(conn, url, :empty)
    one = populate(s, 1..1)
    {_, n} = open(conn, url, :one)
    populate(s, 2..12)
    {v, m} = open(conn, url, :full)
    assert m.sql <= n.sql + 4
    assert m.repeated <= n.repeated + 2
    render_patch(v, root <> "/journal?day=#{Date.add(s.day, 1)}")
    {_, patch} = probe(:patch, fn -> render_patch(v, url) end)
    assert patch.sql <= 25
    assert m.sql <= 60

    notify = fn ->
      area = [s.branch.id, one.person.id, 0, 9_999_999_999_999_999]
      send(v.pid, {:journal_batch, o, nil, nil, [%{"kind" => "occupancy", "areas" => [area]}]})
      render(v)
    end

    {_, notification} = probe(:notification, notify)
    assert notification.sql in 3..15

    {_, _, ignored} =
      QueryProbe.capture(fn ->
        send(
          v.pid,
          {:journal_batch, o, nil, nil,
           [%{"kind" => "occupancy", "areas" => [[s.branch.id, one.person.id, 0, 1]]}]}
        )

        render(v)
      end)

    assert Enum.map(ignored, &QueryProbe.source/1) == ~w(workplace_sessions memberships)
    {_, _, color} = QueryProbe.capture(fn -> render_patch(v, url <> "&color=service") end)

    refute Enum.any?(
             color,
             &(QueryProbe.source(&1) in ~w(schedule_rules performer_occupancies bookings class_sessions))
           )

    if System.get_env("TAB_LOAD") == "1", do: tab_load(conn, url, s, one)

    if System.get_env("PROFILE") do
      times = for _ <- 1..31, do: elem(:timer.tc(notify), 0) / 1000
      IO.inspect(Enum.at(Enum.sort(times), 29), label: "tab p95")
    end

    visit_url = "/panel/companies/#{o}/visits/#{one.id}?day=#{s.day}"
    {card, cost} = open(conn, visit_url, :visit)
    assert cost.sql <= 80

    {html, _, history} =
      QueryProbe.capture(fn -> render_patch(card, visit_url <> "&tab=history") end)

    refute html =~ "visit-finance-"

    refute Enum.any?(
             history,
             &(QueryProbe.source(&1) in ~w(schedule_rules payment_shares payment_stores))
           )

    render_patch(card, visit_url)
    assert has_element?(card, "#visit-finance")
    {overview, _} = open(conn, root <> "/day-overview", :overview)
    tick = :sys.get_state(overview.pid).socket.assigns.tick

    {_, timer} =
      probe(:timer, fn ->
        send(overview.pid, {:timeout, tick, :refresh_day})
        render(overview)
      end)

    assert timer.sql < 76
    worker = account("Teacher")
    grant(s.owner, s.org, worker, :performer, [s.branch])
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, o, one.person.id, worker.id)
    {_, staff} = open(staff_conn(worker, "teacher@example.test"), url, :performer)
    assert staff.sql <= 60

    assert {:ok, %{finance: nil, price_minor: nil}} =
             Ritmica.Organizations.journal_card(worker.id, o, one.id, true)

    assert {:ok, [%{booking: %{id: id}}]} =
             Ritmica.Scheduling.journal(worker.id, o, s.branch.id, s.day, :day, %{})

    assert id == one.id
  end

  test "old and new positions include shared performers across local date boundaries" do
    branch = %{id: 1, time_zone: "Europe/Moscow"}
    first = ~D[2026-03-15]
    midnight = DateTime.to_unix(~U[2026-03-15 21:00:00Z], :microsecond)
    old = [2, 17, midnight - 60_000_000, midnight]
    moved = [2, 17, midnight, midnight + 60_000_000]

    impact = fn areas, day, ids ->
      RitmicaWeb.JournalRelay.impact(
        [%{"kind" => "occupancy", "areas" => areas}],
        branch,
        day,
        1,
        MapSet.new(ids)
      )
    end

    assert impact.([old, moved], first, [17]) == :occupancy
    assert impact.([old, moved], Date.add(first, 1), [17]) == :occupancy
    assert impact.([old], Date.add(first, 1), [17]) == :none
    assert impact.([moved], first, [17]) == :none
    assert impact.([old, moved], first, [18]) == :none
  end

  test "role loss clears finance and access loss clears the whole visit" do
    s = managed(:pro)
    one = populate(s, 1..1)
    desk = account("Desk")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    url = "/panel/companies/#{s.org.id}/visits/#{one.id}?day=#{s.day}"
    {:ok, v, _} = live(staff_conn(desk, "desk-card@example.test"), url)
    assert has_element?(v, "#visit-finance")

    assert {:ok, _} =
             Ritmica.Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"finance" => false},
               :any
             )

    send(v.pid, :workplace_access_changed)
    refute render(element(v, "#visit-sheet")) =~ "₽"
    assert %{price_minor: nil, finance: nil} = :sys.get_state(v.pid).socket.assigns.visit
    refute render_patch(v, url <> "&tab=history") =~ "visit-finance-"

    assert {:ok, _} =
             Ritmica.Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"journal" => false},
               :any
             )

    send(v.pid, :workplace_access_changed)
    refute has_element?(v, "#visit-sheet")

    assert %{visit: nil, history: [], client_path: nil, rows: []} =
             :sys.get_state(v.pid).socket.assigns
  end

  test "missing batch forces reconciliation even when the next date is outside the period" do
    s = managed(:pro)
    conn = staff_conn(s.owner, "gap@example.test")
    url = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"
    {:ok, v, _} = live(conn, url)
    irrelevant = [%{"kind" => "occupancy", "areas" => [[s.branch.id, 1, 0, 1]]}]
    send(v.pid, {:journal_batch, s.org.id, nil, make_ref(), irrelevant})
    render(v)
    one = populate(s, 1..1)
    send(v.pid, {:journal_batch, s.org.id, make_ref(), make_ref(), irrelevant})
    render(v)
    assert [%{booking: %{id: id}}] = :sys.get_state(v.pid).socket.assigns.rows
    assert id == one.id
    {:ok, reconnected, _} = live(conn, url)
    assert [%{booking: %{id: ^id}}] = :sys.get_state(reconnected.pid).socket.assigns.rows
  end

  defp tab_load(conn, url, s, one) do
    org = s.org.id
    RitmicaWeb.JournalRelay.switch(nil, org)

    for count <- [1, 10, 50, 200] do
      views =
        for _ <- 1..count do
          {:ok, v, _} = live(conn, url)
          v
        end

      scope = %{
        "org" => org,
        "kind" => "occupancy",
        "areas" => [[s.branch.id, one.person.id, 0, 9_999_999_999_999_999]]
      }

      {us, _} =
        :timer.tc(fn ->
          for _ <- 1..10,
              do: send(RitmicaWeb.JournalRelay, {:notification, :journal_schedule, scope})

          assert_receive {:journal_batch, ^org, _, version, batch}, 2000
          assert length(batch) == 10

          for v <- views do
            render(v)
            assert :sys.get_state(v.pid).socket.assigns.journal_version == version
          end
        end)

      IO.inspect({count, us / 1000}, label: "10 signals to all renders")
      for v <- views, do: GenServer.stop(v.pid, :normal)
    end
  end

  defp period(s, actor, opts \\ %{}) do
    request =
      Map.merge(
        %{
          filters: %{},
          statuses: RitmicaWeb.WorkplaceLive.JournalFilters.statuses(),
          windows: false,
          spaces: false,
          space_ids: [],
          page: nil,
          sort: ""
        },
        opts
      )

    Ritmica.Organizations.journal_period(
      actor,
      s.org.id,
      s.branch.id,
      s.day,
      Map.get(opts, :view, :day),
      request
    )
  end

  test "one read scope, no audit setup or writes, separate payment access and archived history" do
    s = managed(:pro)
    one = populate(s, 1..1)
    worker = account("Teacher")
    grant(s.owner, s.org, worker, :performer, [s.branch])

    {:ok, _} =
      Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, one.person.id, worker.id)

    assert {:error, :forbidden} = period(s, worker.id, %{filters: %{payment_status: :paid}})
    assert {:error, :forbidden} = period(s, account().id)
    assert {:ok, %{rows: [_]}} = period(s, s.owner.id, %{filters: %{payment_status: :unpaid}})
    assert {:ok, %{rows: []}} = period(s, s.owner.id, %{filters: %{payment_status: :paid}})
    assert {:error, :invalid_filters} = period(s, s.owner.id, %{filters: %{performer_ids: []}})
    assert {:ok, %{rows: [row]}} = period(s, worker.id)
    refute Map.has_key?(row.customer, :phone)
    assert is_nil(row.booking.price_minor)
    assert Map.keys(row.booking.terms) == ["service_name"]

    {{:ok, %{rows: [_]}}, _, queries} =
      QueryProbe.capture(fn -> period(s, s.owner.id, %{view: :week}) end, self())

    assert Enum.count(queries, &(QueryProbe.source(&1) == "memberships")) == 1
    assert Enum.count(queries, &(&1.sql =~ ~r/FROM .*"organization_routes".*FOR SHARE/is)) == 1

    for table <- ~w(class_sessions schedule_rules journal_windows) do
      assert Enum.count(
               queries,
               &(QueryProbe.source(&1) == table and not String.starts_with?(&1.sql, "SELECT TRUE"))
             ) == 1
    end

    refute Enum.any?(queries, &(&1.sql =~ ~r/set_config|\b(INSERT|DELETE|UPDATE)\b/i))
    assert is_nil(Repo.organization_prefix())

    assert_raise ArgumentError, "write during journal read", fn ->
      Ritmica.Access.read_journal(s.owner.id, s.org.id, fn _, _ ->
        assert Task.await(Task.async(fn -> Repo.organization_prefix() end)) == nil
        Repo.update_all(Ritmica.Scheduling.Booking, set: [attendance: :waiting])
      end)
    end

    assert {:ok, _} = Ritmica.Bookings.cancel(s.owner.id, s.org.id, "cancel", one.id, "Cancelled")

    assert {:ok, _} =
             Ritmica.Identity.dismiss_staff(s.owner.id, s.org.id, {:performer, one.person.id})

    assert {:error, :forbidden} = period(s, worker.id)
    assert {:ok, %{rows: [archived], performers: [%{active: false}]}} = period(s, s.owner.id)
    assert archived.performer.id == one.person.id
    assert archived.booking.status == :cancelled
  end

  test "list keeps a stable page for tied starts, grid stays complete, expired session redirects" do
    s = managed(:pro)
    populate(s, 1..1)
    Ritmica.SchedulingFixtures.shared_space!(s, 40)
    populate(s, 2..31)
    assert {:ok, %{rows: rows}} = period(s, s.owner.id)
    ids = Enum.map(rows, & &1.booking.id)
    assert length(ids) == 31
    assert {:ok, %{rows: first}} = period(s, s.owner.id, %{view: :list})
    assert {:ok, %{rows: [last]}} = period(s, s.owner.id, %{view: :list, page: "2"})
    assert Enum.map(first ++ [last], & &1.booking.id) == Enum.sort(ids)
    url = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}&view=list"
    conn = staff_conn(s.owner, "list@example.test")
    assert {:ok, v, _} = live(conn, url)
    assert has_element?(v, "#journal-list-rows-pages-next")
    render_change(v, "journal-sort", %{"sort" => "service"})
    assert_patch(v) =~ "journal_sort=service"
    v |> element("#journal-list-rows-pages-next") |> render_click()
    assert has_element?(v, "#open-visit-#{last.booking.id}")
    refute has_element?(v, "#open-visit-#{hd(ids)}")

    Repo.update_all(Ritmica.Workplace.Session,
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    render_patch(v, url)
    assert_redirect(v, "/panel/sign-in")
  end

  defp open(conn, url, label) do
    {r, a} = probe({label, :http}, fn -> get(conn, url) end)
    {{:ok, v, _}, b} = probe({label, :connect}, fn -> live(r) end)
    {v, %{sql: a.sql + b.sql, repeated: a.repeated + b.repeated}}
  end

  defp probe(label, fun) do
    {r, t, qs} =
      QueryProbe.capture(
        fun,
        if(match?({mode, _} when mode in [:master, :pro], label), do: self(), else: :all)
      )

    repeated = length(qs) - length(Enum.uniq_by(qs, &{&1.sql, &1.params}))

    if System.get_env("PROFILE") do
      bytes =
        case r do
          %Plug.Conn{resp_body: body} -> byte_size(body)
          {:ok, _, html} -> byte_size(html)
          html -> byte_size(html)
        end

      IO.inspect(
        {label, length(qs), repeated, Enum.sum_by(qs, & &1.rows), bytes, Float.round(t, 2),
         Float.round(Enum.sum_by(qs, & &1.pool), 3)}
      )
    end

    {r, %{sql: length(qs), repeated: repeated}}
  end
end
