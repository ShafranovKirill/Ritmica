defmodule Ritmica.ReadPlansTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{OrganizationStorage, QueryProbe}
  alias Ritmica.Scheduling.{Groups, Journal}

  test "replay journal and participant SQL against a temporary booking history" do
    assert Repo.config()[:database] == "ritmica_test"
    s = provisioned_studio("history-probe")
    p = performer(s)
    shift(s, p)
    %{sessions: [session]} = series(s, p, [moment(s, ~T[14:00:00])], 12)
    org = s.org.id
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, org, [:group_classes])
    prefix = OrganizationStorage.studio_prefix(org)
    source = ~s("#{prefix}"."bookings")
    day = query(source, fn -> Journal.list(s.owner.id, org, s.branch.id, s.day, :day) end)

    middle =
      query(source, fn ->
        Journal.list(s.owner.id, org, s.branch.id, Date.add(s.day, -490), :day)
      end)

    participants =
      query(source, fn -> Groups.session(s.owner.id, org, s.branch.id, session.id) end)

    Repo.query!(
      "CREATE TEMP TABLE probe_bookings (LIKE #{source} INCLUDING DEFAULTS INCLUDING INDEXES) ON COMMIT DROP"
    )

    Repo.query!(
      """
      INSERT INTO probe_bookings(id,organization_id,branch_id,service_id,customer_id,
         performer_id,session_id,occupancy_id,source,status,starts_at,ends_at,price_minor,currency,terms,inserted_at,updated_at)
      SELECT n,$1,$2,$3,$4,
         CASE WHEN n<=100000 AND n%5<>0 THEN $5::bigint END,
         CASE WHEN n>100000 THEN $6::bigint WHEN n%5=0 THEN n+1000000 END,
         CASE WHEN n<=100000 AND n%5<>0 THEN n END,'staff',CASE WHEN n>100001 THEN 'cancelled' ELSE 'confirmed' END,
         t,t+interval '30 min',10000,'RUB','{}',t,t
      FROM (SELECT n,$7::timestamp + ((n-99000)/100.0)*interval '1 day' AS t
            FROM generate_series(1,100010) n) src
      """,
      [org, s.branch.id, s.service.id, s.customer.id, p.id, session.id, moment(s, ~T[10:00:00])],
      timeout: 30_000
    )

    Repo.query!(
      "CREATE TEMP TABLE probe_sessions (LIKE #{prefix}.class_sessions INCLUDING INDEXES) ON COMMIT DROP"
    )

    Repo.query!("INSERT INTO probe_sessions SELECT * FROM #{prefix}.class_sessions")

    Repo.query!("""
    INSERT INTO probe_sessions
    SELECT (jsonb_populate_record(s,jsonb_build_object('id',b.session_id,'occupancy_id',b.session_id,
      'starts_at',b.starts_at,'ends_at',b.ends_at))).*
    FROM #{prefix}.class_sessions s CROSS JOIN probe_bookings b
    WHERE b.session_id>1000000
    """)

    Repo.query!("ANALYZE probe_sessions")
    Repo.query!("ANALYZE probe_bookings")
    original = measure("day/base", day)
    mid = measure("middle/base", middle)
    group = measure("group/base", participants)
    assert length(group) == 10
    assert length(original) == 102
    Repo.query!("CREATE INDEX probe_end ON probe_bookings (organization_id,branch_id,ends_at)")
    assert original == measure("day/end", day)
    assert mid == measure("middle/end", middle)

    IO.inspect(Repo.query!("SELECT pg_relation_size('probe_end')").rows, label: "probe_end")
    Repo.query!("DROP INDEX pg_temp.probe_end")

    Repo.query!(
      "CREATE INDEX probe_session ON probe_bookings (organization_id,session_id,id) WHERE session_id IS NOT NULL"
    )

    assert group == measure("group/session", participants)

    Repo.query!(
      "CREATE INDEX probe_range ON probe_bookings USING gist (organization_id,branch_id,tsrange(starts_at,ends_at,'[)'))"
    )

    for {label, {sql, params}, expected} <- [{"day", day, original}, {"middle", middle, mid}] do
      pattern = ~r/(\w+)\."starts_at" < (\$\d+).*?\1\."ends_at" > (\$\d+)/
      [_, t, upper, lower] = Regex.run(pattern, sql)

      revised =
        String.replace(
          sql,
          ~s(#{t}."starts_at" < #{upper}),
          "tsrange(#{t}.starts_at,#{t}.ends_at,'[)') && tsrange(#{lower},#{upper},'[)') AND #{t}.starts_at < #{upper}"
        )

      assert expected == measure(label <> "/range", {revised, params})
    end

    for name <- ~w(probe_session probe_range) do
      IO.inspect(Repo.query!("SELECT pg_relation_size('#{name}')").rows, label: name)
    end
  end

  defp query(source, fun) do
    {{:ok, _}, _, qs} = QueryProbe.capture(fun, self())
    q = Enum.find(qs, &String.contains?(&1.sql, "FROM " <> source))
    assert q

    sql =
      q.sql
      |> String.replace(source, "pg_temp.probe_bookings")
      |> String.replace(
        String.replace(source, "bookings", "class_sessions"),
        "pg_temp.probe_sessions"
      )

    {sql, q.params}
  end

  defp measure(label, {sql, params}) do
    rows = Repo.query!(sql, params).rows

    samples =
      for _ <- 1..31 do
        %{rows: [[[%{"Plan" => root, "Execution Time" => ms}]]]} =
          Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> sql, params)

        {ms, root}
      end

    {ms, root} = Enum.at(Enum.sort(samples), 15)

    IO.inspect(
      {label, length(rows), ms, elem(Enum.at(Enum.sort(samples), 29), 0),
       root["Local Hit Blocks"], root["Local Read Blocks"], scans(root)},
      limit: :infinity
    )

    rows
  end

  defp scans(node) do
    own =
      if node["Relation Name"] == "probe_bookings" or node["Index Name"] == "probe_range" do
        [
          {node["Node Type"], node["Index Name"], node["Actual Rows"],
           node["Rows Removed by Filter"], node["Actual Loops"]}
        ]
      else
        []
      end

    own ++ Enum.flat_map(node["Plans"] || [], &scans/1)
  end
end
