defmodule Ritmica.IndexCostTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{OrganizationStorage, QueryProbe}
  alias Ritmica.Scheduling.Groups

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

    profiles =
      for {label, offset} <- [{"day", 0}, {"middle", -490}, {"archive", -989}, {"empty", -1100}] do
        q =
          query(source, fn ->
            Ritmica.Organizations.journal_period(
              s.owner.id,
              org,
              s.branch.id,
              Date.add(s.day, offset),
              :day,
              %{
                filters: %{},
                statuses: RitmicaWeb.WorkplaceLive.JournalFilters.statuses(),
                windows: false,
                spaces: false,
                space_ids: [],
                page: nil,
                sort: ""
              }
            )
          end)

        {label, q}
      end

    participants =
      query(source, fn -> Groups.session(s.owner.id, org, s.branch.id, session.id) end)

    Repo.query!(
      "CREATE TABLE probe_bookings (LIKE #{source} INCLUDING DEFAULTS INCLUDING INDEXES)"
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
    {left, right} = Ritmica.Scheduling.Calendar.bounds(s.day, s.branch)

    for {id, start, finish} <- [{1, -30, 0}, {2, -15, 15}, {3, 0, 30}, {4, 1440, 1470}] do
      Repo.query!("UPDATE probe_bookings SET starts_at=$1,ends_at=$2 WHERE id=$3", [
        DateTime.add(left, start, :minute),
        DateTime.add(left, finish, :minute),
        id
      ])
    end

    assert [[2], [3]] =
             Repo.query!(
               "SELECT id FROM probe_bookings WHERE id<=4 AND starts_at<$1 AND ends_at>$2 ORDER BY id",
               [right, left]
             ).rows

    group = measure("group/base", participants)
    assert length(group) == 10

    assert [[9]] =
             Repo.query!(
               "SELECT count(*) FROM probe_bookings WHERE session_id=$1 AND status='cancelled'",
               [session.id]
             ).rows

    original = for {label, q} <- profiles, do: {label, q, measure(label <> "/base", q)}
    writes("base")

    for {name, ddl} <- [
          {"participants", "(organization_id,session_id,id) WHERE session_id IS NOT NULL"},
          {"ending", "(organization_id,branch_id,ends_at)"},
          {"span", "USING gist (organization_id,branch_id,tsrange(starts_at,ends_at,'[)'))"}
        ] do
      {us, _} =
        :timer.tc(fn -> Repo.query!("CREATE INDEX probe_candidate ON probe_bookings " <> ddl) end)

      IO.inspect({name, us, Repo.query!("SELECT pg_relation_size('probe_candidate')").rows})

      if name == "participants" do
        assert group == measure(name, participants)
      else
        for {label, {sql, params}, expected} <- original do
          sql =
            if name == "span" do
              pattern = ~r/(\w+)\."starts_at" < (\$\d+).*?\1\."ends_at" > (\$\d+)/
              [_, t, upper, lower] = Regex.run(pattern, sql)

              String.replace(
                sql,
                ~s(#{t}."starts_at" < #{upper}),
                "tsrange(#{t}.starts_at,#{t}.ends_at,'[)') && tsrange(#{lower},#{upper},'[)') AND #{t}.starts_at < #{upper}"
              )
            else
              sql
            end

          assert expected == measure(label <> "/" <> name, {sql, params})
        end
      end

      writes(name)
      Repo.query!("DROP INDEX probe_candidate")
    end
  end

  defp writes(name) do
    # Each candidate starts with a fresh heap and matching indexes. Aborted
    # row versions from the write samples must not affect later read plans.
    Repo.query!("CREATE TABLE probe_writes (LIKE probe_bookings INCLUDING INDEXES)")
    Repo.query!("INSERT INTO probe_writes SELECT * FROM probe_bookings ORDER BY id")
    Repo.query!("ANALYZE probe_writes")

    for {kind, statement} <- [
          {"insert",
           "INSERT INTO probe_writes SELECT (jsonb_populate_record(b,jsonb_build_object('id',id+200000,'session_id',session_id+2000000))).* FROM probe_writes b WHERE id BETWEEN 10 AND 500 AND session_id IS NOT NULL"},
          {"cancel",
           "UPDATE probe_writes SET status='cancelled' WHERE id BETWEEN 10 AND 500 AND session_id IS NOT NULL"},
          {"move",
           "UPDATE probe_writes SET starts_at=starts_at+interval '2 hours',ends_at=ends_at+interval '2 hours' WHERE id BETWEEN 10 AND 134 AND session_id IS NULL"}
        ] do
      samples =
        for _ <- 1..21 do
          Repo.query!("SAVEPOINT costs", [], sandbox_subtransaction: false)

          [[[%{"Execution Time" => ms, "Plan" => plan}]]] =
            Repo.query!("EXPLAIN (ANALYZE,WAL,BUFFERS,FORMAT JSON) " <> statement).rows

          Repo.query!("ROLLBACK TO costs", [], sandbox_subtransaction: false)
          Repo.query!("RELEASE costs", [], sandbox_subtransaction: false)
          {ms, plan["WAL Bytes"]}
        end

      IO.inspect({name, kind, Enum.at(Enum.sort(samples), 10), Enum.at(Enum.sort(samples), 19)})
    end

    Repo.query!("DROP TABLE probe_writes")
  end

  defp query(source, fun) do
    {{:ok, _}, _, qs} = QueryProbe.capture(fun, self())

    q =
      Enum.find(
        qs,
        &(String.contains?(&1.sql, "FROM " <> source) and String.contains?(&1.sql, "ORDER BY"))
      )

    assert q

    sql =
      q.sql
      |> String.replace(source, "probe_bookings")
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
       root["Shared Hit Blocks"], root["Shared Read Blocks"], scans(root)},
      limit: :infinity
    )

    rows
  end

  defp scans(node) do
    own =
      if node["Relation Name"] == "probe_bookings" or node["Index Name"] == "probe_candidate" do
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
