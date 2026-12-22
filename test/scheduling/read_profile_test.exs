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
    probe(:patch, fn -> render_patch(v, url) end)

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
