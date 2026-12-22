defmodule Ritmica.ExperimentsTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.ReadProfile
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures
  alias Ritmica.{Organizations, QueryProbe}
  alias Ritmica.Scheduling.Calendar
  alias RitmicaWeb.DayOverviewNavigation
  @endpoint RitmicaWeb.Endpoint
  @moduletag timeout: 180_000
  setup do: capture_workplace_mail()

  defp sample(label, fun) do
    for _ <- 1..3, do: fun.()
    runs = for _ <- 1..32, do: QueryProbe.capture(fun)
    {result, _, qs} = hd(runs)
    times = Enum.sort(for {_, ms, _} <- runs, do: ms)

    costs =
      for {_, _, rows} <- runs, q <- rows do
        key =
          cond do
            QueryProbe.source(q) in ~w(workplace_sessions memberships accounts organizations organization_routes membership_branches) ->
              :scope

            q.sql =~ "JOIN" ->
              :joins

            true ->
              :other
          end

        {key, q.db}
      end

    db =
      Map.new(Enum.group_by(costs, &elem(&1, 0), &elem(&1, 1)), fn {key, v} ->
        {key, Float.round(Enum.sum(v) / 32, 3)}
      end)

    IO.inspect(
      {label, Enum.at(times, 30), List.last(times), length(qs), Enum.sum_by(qs, & &1.rows),
       byte_size(result), db},
      limit: :infinity
    )

    {result, qs}
  end

  test "four read paths" do
    s = managed(:pro)
    publish(s)
    populate(s, 1..12)
    hot = fn -> get(build_conn(), path(s, %{})).resp_body end
    {body, _} = sample(:day, hot)
    assert length(Jason.decode!(body)["data"]["slots"]) == 456
    mfa = {Ritmica.Scheduling.BookingWeek, :calculate, 6}
    :erlang.trace(self(), true, [:call])

    try do
      1 = :erlang.trace_pattern(mfa, true, [:call_time])
      for _ <- 1..32, do: hot.()
      {:call_time, stats} = :erlang.trace_info(mfa, :call_time)
      IO.inspect(stats, label: "calculate calls seconds microseconds")
    after
      :erlang.trace_pattern(mfa, false, [:call_time])
      :erlang.trace(self(), false, [:call])
    end

    groups()
    conn = staff_conn(s.owner, "profile@example.test")
    url = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"

    sample(:period, fn ->
      {:ok, %{rows: rows}} =
        Organizations.journal_period(s.owner.id, s.org.id, s.branch.id, s.day, :day, %{
          filters: %{},
          statuses: RitmicaWeb.WorkplaceLive.JournalFilters.statuses(),
          windows: false,
          spaces: false,
          space_ids: [],
          page: nil,
          sort: ""
        })

      assert length(rows) == 12
      <<>>
    end)

    sample(:http, fn -> get(conn, url).resp_body end)

    sample(:journal, fn ->
      {:ok, v, html} = live(get(conn, url))
      GenServer.stop(v.pid, :normal)
      html
    end)

    overview()
  end

  defp groups do
    alias Ritmica.Publication
    s = managed(:pro, "groups-exp")
    people = for i <- 1..12, do: populate(s, i..i).person
    p = hd(people)
    shared_space!(s, 48)
    a = s.owner.id
    o = s.org.id
    {:ok, cat} = Ritmica.Catalog.create_category(a, o, %{name: "Groups", format: "group"})

    {:ok, group} =
      Ritmica.Catalog.create_service(a, o, %{
        name: "Group",
        category_id: cat.id,
        service_type: "group",
        capacity: 4,
        duration_minutes: 60
      })

    g = %{s | service: group}

    for person <- people do
      offer(g, person, s.branch)
      for d <- 1..6, do: shift(s, person, %{day: Date.add(s.day, d), weekday: nil})
    end

    {:ok, _} = Publication.save_draft(a, o, %{})
    {:ok, address} = Ritmica.SiteAddresses.claim(s.operator.id, o, :custom, "audit.example.test")
    {:ok, _} = Ritmica.SiteAddresses.verify(s.operator.id, o, address.id)
    {:ok, _} = Ritmica.SiteAddresses.set_primary(s.operator.id, o, address.id)
    {:ok, primary} = Publication.preview(a, o)
    {:ok, _} = Publication.mark_ready(a, o, primary.revision)
    {:ok, _} = Publication.publish(s.operator.id, o, primary.revision, "primary")

    {:ok, form} =
      Publication.create_form(a, o, %{"name" => "Mixed", "slug" => "mixed", "type" => "custom"})

    values = %{
      "conditional" => Map.put(Publication.ConditionalPaths.defaults(), "kind", "mixed"),
      "individual" => Publication.IndividualScenario.defaults()
    }

    {:ok, page} = Publication.save_draft(a, o, form.id, values, form.revision)
    {:ok, _} = Publication.mark_ready(a, o, page.id, page.revision, nil)
    {:ok, _} = Publication.publish(s.operator.id, o, page.id, page.revision, "form")
    url = "/public/#{s.org.slug}/f/mixed"
    base = %{branch_id: s.branch.id, date: s.day}

    read = fn ->
      get(
        build_conn(),
        url <> "/availability?" <> URI.encode_query(Map.put(base, :view, "groups"))
      ).resp_body
    end

    {empty, _} = sample(:empty, read)
    assert Jason.decode!(empty)["data"]["sessions"] == []
    %{sessions: [first]} = series(g, p, [moment(s, ~T[14:00:00])], 4)

    {:ok, [id]} =
      Ritmica.Bookings.book(a, o, "seats", s.customer.id, [
        %{branch_id: s.branch.id, session_id: first.id}
      ])

    {:ok, _} =
      Ritmica.OrganizationStorage.run(o, fn ->
        {:ok,
         Repo.get!(Ritmica.Scheduling.Booking, id)
         |> Ecto.Changeset.change(seats: 2)
         |> Repo.update!()}
      end)

    {one, _} = sample(:single, read)
    assert [%{"remaining" => 2}] = Jason.decode!(one)["data"]["sessions"]

    for person <- people do
      starts =
        for d <- 0..6,
            h <- [12, 14, 16, 18],
            person != p or d != 0 or h != 14,
            do: moment(s, Time.new!(h, 0, 0), Date.add(s.day, d))

      %{sessions: sessions} = series(g, person, starts, 4)

      for row <- sessions, person == p do
        {:ok, [_]} =
          Ritmica.Bookings.book(a, o, "group-#{row.id}", s.customer.id, [
            %{branch_id: s.branch.id, session_id: row.id}
          ])
      end
    end

    {body, qs} = sample(:week, read)
    rows = Jason.decode!(body)["data"]["sessions"]
    assert length(rows) == 336
    assert length(Enum.uniq_by(rows, & &1["session_id"])) == 336
    assert Enum.count(rows, &(&1["remaining"] == 2)) == 1
    assert Enum.count(rows, &(&1["remaining"] == 3)) == 27
    q = Enum.find(qs, &(QueryProbe.source(&1) == "class_sessions"))
    IO.inspect(q.db, label: "week SQL ms")

    for [line] <- Repo.query!("EXPLAIN (ANALYZE) " <> q.sql, q.params).rows,
        line =~ "actual time",
        do: IO.puts(String.replace(line, ~r/  \(cost=.*?\)/, ""))
  end

  defp overview do
    s = today_studio("overview-clock")

    {:ok, v, _} =
      live(
        staff_conn(s.owner, "clock@example.test"),
        DayOverviewNavigation.path(s.org.id, s.branch.id)
      )

    tick = fn ->
      send(v.pid, {:timeout, :sys.get_state(v.pid).socket.assigns.tick, :refresh_day})
      render(v)
    end

    sample(:idle, tick)

    sample(:due, fn ->
      :sys.replace_state(v.pid, fn st ->
        put_in(
          st.socket.assigns.blocks.visits,
          {:ok, %{upcoming: [%{starts_at: DateTime.add(DateTime.utc_now(), -1)}], pending: []}}
        )
      end)

      tick.()
    end)

    sample(:change, fn ->
      send(
        v.pid,
        {:journal_batch, s.org.id, nil, nil,
         [%{"kind" => "occupancy", "areas" => [[s.branch.id, 1, 0, 9_999_999_999_999_999]]}]}
      )

      render(v)
    end)
  end

  defp today_studio(slug) do
    s = studio(slug)
    now = DateTime.utc_now()
    offset = now.hour - 11
    zone = "Etc/GMT#{if offset >= 0, do: "+", else: "-"}#{abs(offset)}"

    {:ok, branch} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        time_zone: zone,
        booking_notice_minutes: 0
      })

    %{s | branch: branch, day: Calendar.local_date(now, branch)}
  end
end
