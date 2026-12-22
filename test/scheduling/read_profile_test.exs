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
      assert m.sql <= n.sql + 4
      assert m.repeated <= n.repeated + 2
      assert max(k.sql, j.sql) <= all_n.sql + 2
      assert max(k.repeated, j.repeated) <= all_n.repeated + 2
    end
  end

  defp day(s, filter, label) do
    {response, n} = probe({s.org.mode, label}, fn -> get(build_conn(), path(s, filter)) end)
    %{"slots" => slots, "sessions" => []} = json_response(response, 200)["data"]

    {slots, n}
  end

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
      send(v.pid, {:notification, :journal_schedule, %{"org" => o}})
      render(v)
    end

    probe(:notification, notify)

    if System.get_env("PROFILE") do
      times = for _ <- 1..31, do: elem(:timer.tc(notify), 0) / 1000
      IO.inspect(Enum.at(Enum.sort(times), 29), label: "tab p95")
    end

    open(conn, "/panel/companies/#{o}/visits/#{one.id}?day=#{s.day}", :visit)
    {overview, _} = open(conn, root <> "/day-overview", :overview)
    tick = :sys.get_state(overview.pid).socket.assigns.tick

    probe(:timer, fn ->
      send(overview.pid, {:timeout, tick, :refresh_day})
      render(overview)
    end)

    worker = account("Teacher")
    grant(s.owner, s.org, worker, :performer, [s.branch])
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, o, one.person.id, worker.id)
    open(staff_conn(worker, "teacher@example.test"), url, :performer)

    assert {:ok, [%{booking: %{id: id}}]} =
             Ritmica.Scheduling.journal(worker.id, o, s.branch.id, s.day, :day, %{})

    assert id == one.id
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
