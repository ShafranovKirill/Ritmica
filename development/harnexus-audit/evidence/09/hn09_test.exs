defmodule Ritmica.HN09Test do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]
  alias Ritmica.{Customers, Bookings, Reports, PublicBooking, Publication, Organizations}
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  def event(e, m, d, t) do
    :ets.insert(t, {System.unique_integer([:monotonic]), self(), List.last(e), m, d})
  end

  def measure(tag, pid, f) do
    t = :ets.new(:audit, [:public, :ordered_set])

    :ok =
      :telemetry.attach_many(
        t,
        [[:ritmica, :repo, :query], [:ritmica, :scheduling, :projection_rebuild]],
        &__MODULE__.event/4,
        t
      )

    result =
      try do
        f.()
      after
        :telemetry.detach(t)
      end

    events = :ets.tab2list(t)
    :ets.delete(t)
    sql = for {_, ^pid, :query, m, d} <- events, do: {d.query, d.params, m.query_time}
    assert sql != []
    rebuild = Enum.count(events, &(elem(&1, 1) == pid and elem(&1, 2) == :projection_rebuild))

    IO.inspect(
      {tag, length(sql), rebuild,
       Enum.frequencies_by(sql, fn {q, _, _} -> hd(String.split(q)) end),
       div(Enum.sum(for {_, _, x} <- sql, do: x), 1000)},
      limit: :infinity
    )

    Process.put(tag, sql)
    result
  end

  test "audit" do
    for managed <- [false, true], do: audit(managed)
  end

  defp audit(managed) do
    assert Repo.config()[:database] == "ritmica_test"
    s = provisioned_studio("audit-nine-#{managed}")
    {u, o, b, d} = {s.owner.id, s.org.id, s.branch.id, s.day}

    if managed do
      Repo.get!(Organizations.OwnerSetup, o)
      |> Ecto.Changeset.change(setup_owner_id: u, setup_step: :complete)
      |> Repo.update!()
    end

    p = performer(s)

    hours = fn person ->
      if managed,
        do:
          rule(s, person, %{day: d, kind: :shift, starts_at: ~T[08:00:00], ends_at: ~T[20:00:00]}),
        else: shift(s, person)
    end

    if managed do
      {:ok, _} =
        Organizations.update_branch(u, o, b, %{
          address: "Test",
          opening_hours: %{
            "days" => Enum.map(1..7, &to_string/1),
            "from" => "08:00",
            "to" => "20:00"
          }
        })
    end

    hours.(p)
    public!(s)
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:online_booking, :reports_and_payroll])

    Ritmica.SiteAddresses.permanent(o)
    |> Ecto.Changeset.change(dns: :verified, https: :verified, verified_at: DateTime.utc_now())
    |> Repo.update!()

    {:ok, _} = Publication.save_draft(u, o, %{})
    {:ok, draft} = Publication.preview(u, o)
    {:ok, _} = Publication.mark_ready(u, o, draft.revision)
    {:ok, _} = Publication.publish(u, o, draft.revision, "initial-release")

    {:ok, page} =
      Publication.create_form(u, o, %{
        "name" => "Classic",
        "slug" => "classic",
        "type" => "classic"
      })

    {:ok, _} = Publication.mark_ready(u, o, page.id, 1, nil)
    {:ok, _} = Publication.publish(s.operator.id, o, page.id, 1, "classic", nil)
    form = {s.org.slug, {:slug, "classic"}, nil}
    path = "/admin/organizations/#{o}/branches/#{b}/journal?view=day&day="
    conn = staff_conn(s.owner, "audit-nine-#{managed}@example.test")
    {:ok, v, _} = live(conn, path <> to_string(Date.add(d, 1)))
    prefix = Ritmica.OrganizationStorage.studio_prefix(o)
    IO.inspect({:managed, s.org.mode, managed})

    for n <- [1, 6, 7] do
      if n == 7 do
        for j <- 2..6, do: hours.(performer(s, "Staff #{j}"))
      end

      for i <-
            (case n do
               1 -> [1]
               6 -> 2..6
               7 -> []
             end) do
        c =
          if i == 1 do
            s.customer
          else
            {:ok, c} = Customers.create(u, o, b, %{name: "Client #{i}", phone: "+7999000000#{i}"})
            c
          end

        {:ok, [_]} =
          Bookings.book(u, o, "nine-#{i}", c.id, [
            selection(s, moment(s, Time.new!(8 + i, 0, 0)), p)
          ])
      end

      for state <- [:first, :warm] do
        measure({n, state}, v.pid, fn -> render_patch(v, path <> to_string(d)) end)
        assert length(:sys.get_state(v.pid).socket.assigns.rows) == min(n, 6)
        render_patch(v, path <> to_string(Date.add(d, 1)))
      end

      {:ok, rows} =
        measure({n, :list}, self(), fn -> Ritmica.Scheduling.Journal.list(u, o, b, d, :day) end)

      assert length(rows) == min(n, 6)

      {:ok, %{rows: matches}} =
        measure({n, :search}, self(), fn -> Customers.search(u, o, b, {:name, "Client"}, 8) end)

      assert length(matches) == min(n, 6)

      for pass <- [:initial, :repeat, :projected] do
        if pass == :projected do
          for row <- Repo.all(Ritmica.Scheduling.Projection, prefix: prefix),
              row.revision != row.projected_revision do
            :ok =
              Ritmica.Scheduling.Projection.perform(%Oban.Job{
                args: %{
                  "version" => 1,
                  "organization_id" => o,
                  "id" => row.id,
                  "revision" => row.revision
                }
              })
          end

          assert Enum.all?(
                   Repo.all(Ritmica.Scheduling.Projection, prefix: prefix),
                   &(&1.revision == &1.projected_revision)
                 )
        end

        {:ok, %{slots: slots}} =
          measure({n, pass}, self(), fn ->
            PublicBooking.availability(form, %{
              "branch_id" => b,
              "service_id" => s.service.id,
              "date" => to_string(d)
            })
          end)

        IO.inspect({:slots, length(slots)})
        if pass == :initial, do: Process.put(:before, slots)
        assert slots == Process.get(:before)
      end

      {:ok, r} = measure({n, :report}, self(), fn -> Reports.branch(u, o, b, d, d) end)
      assert r.visits == %{confirmed: min(n, 6)}

      for key <- [:warm, :list, :search, :initial, :repeat, :projected, :report] do
        queries = Process.get({n, key})

        for {{q, params, _}, idx} <- Enum.with_index(queries),
            String.starts_with?(q, ["SELECT", "WITH", "INSERT"]) do
          tables =
            Regex.scan(~r/(?:FROM|JOIN|INTO) (?:"[^"]+"\.)?"([^"]+)"/, q, capture: :all_but_first)
            |> List.flatten()
            |> Enum.join(",")

          if (key == :projected and n != 1) or
               (n == 6 and key in [:list, :search, :report, :repeat, :warm]),
             do:
               IO.puts(
                 "#{n} #{key} #{idx} #{String.slice(q, 0, 6)} #{if String.contains?(q, "to_regclass"), do: "to_regclass", else: tables}"
               )

          if n == 6 and String.starts_with?(q, "SELECT") and tables != "" and
               ((key in [:list, :search] and idx == 6) or
                  (key == :report and idx in [7, 8, 9, 14, 15]) or
                  (key == :repeat and
                     tables in [
                       "journal_windows",
                       "availability_days",
                       "schedule_rules",
                       "performer_occupancies",
                       "online_booking_hours"
                     ]) or (key == :warm and tables == "performer_occupancies")) do
            [[[%{"Plan" => plan, "Execution Time" => ms}]]] =
              Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> q, params).rows

            IO.puts("PLAN #{key} #{idx} #{ms} ms")
            walk(plan, 0)
          end
        end
      end
    end

    unless managed do
      names =
        ~w(booking_commands_pkey performer_occupancies_no_overlap bookings_session_id_customer_id_index payment_shares_booking_id_index cash_entries_reference_index payment_inbox_organization_id_store_id_event_external_id_index)

      for ns <- ["public", prefix] do
        rows =
          Repo.query!(
            """
             SELECT i.indexname, i.indexdef, c.contype::text, pg_get_constraintdef(c.oid), x.indisvalid
             FROM pg_indexes i JOIN pg_namespace n ON n.nspname=i.schemaname
             JOIN pg_class k ON k.relnamespace=n.oid AND k.relname=i.indexname
             JOIN pg_index x ON x.indexrelid=k.oid
             LEFT JOIN pg_constraint c ON c.conindid=k.oid AND c.contype IN ('p','x','u')
             WHERE i.schemaname=$1 AND i.indexname=ANY($2::text[]) ORDER BY 1
            """,
            [ns, names]
          ).rows

        IO.inspect(
          Enum.map(rows, fn row ->
            Enum.map(row, fn x ->
              if is_binary(x), do: String.replace(x, ns <> ".", "NS."), else: x
            end)
          end),
          limit: :infinity,
          width: 500
        )

        assert length(rows) == if(ns == "public", do: 6, else: 5)
        assert Enum.all?(rows, &List.last/1)

        IO.inspect(
          Repo.query!(
            "SELECT count(*) FROM pg_tables WHERE schemaname=$1 AND tablename='payment_inbox'",
            [ns]
          ).rows
        )
      end
    end
  end

  def walk(p, depth) do
    IO.puts(
      String.duplicate(" ", depth) <>
        Enum.map_join(
          [
            "Node Type",
            "Relation Name",
            "Index Name",
            "Actual Rows",
            "Actual Loops",
            "Rows Removed by Filter",
            "Shared Hit Blocks",
            "Shared Read Blocks",
            "Sort Method"
          ],
          "|",
          &to_string(p[&1])
        )
    )

    Enum.each(p["Plans"] || [], &walk(&1, depth + 1))
  end
end
