defmodule Ritmica.ReadRoutesTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures
  alias Ritmica.{Bookings, OrganizationStorage, Organizations, QueryProbe, Scheduling}
  alias Ritmica.Scheduling.BookingWeek
  alias RitmicaWeb.{FinanceNavigation, GrowthNavigation, OperationsNavigation}
  @endpoint RitmicaWeb.Endpoint
  @moduletag timeout: 180_000
  setup do: capture_workplace_mail()

  setup do
    assert Repo.config()[:database] == "ritmica_test"
    :ok
  end

  test "same paths as the workplace budget" do
    s = studio("audit-empty")
    o = s.org.id
    b = s.branch.id

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, o, [:payments, :passes_and_gift_cards, :crm])

    conn = staff_conn(s.owner, "empty@example.test")
    op = work_conn(s.operator, "op@example.test", "operator")
    root = "/panel/companies/#{o}/locations/#{b}"

    for {c, path, title, label} <- [
          {conn, root <> "/journal?day=2026-12-18&grouping=spaces", "Расписание", "empty"},
          {conn, root <> "/work-schedule", "График работы", "work"},
          {op, "/admin", "Компании", "admin"},
          {conn, FinanceNavigation.path(o, :passes, b), "Выданные абонементы", "passes"},
          {conn, GrowthNavigation.path(o, :categories, b), "Категории", "crm"}
        ] do
      v = open_page(label, c, path)
      assert has_element?(v, "h1", title)
    end
  end

  test "separate schema, calculated schedule and full LiveView paths" do
    s = managed(:pro)
    o = s.org.id
    b = s.branch.id
    conn = staff_conn(s.owner, "managed@example.test")
    root = "/panel/companies/#{o}/locations/#{b}"
    path = root <> "/journal?day=#{s.day}"
    one = populate(s, 1..1)
    open_page("pro1", conn, path)
    populate(s, 2..12)
    v = open_page("pro12", conn, path)
    assert has_element?(v, "h1", "Расписание")

    for {key, query} <- [
          {"week", "&view=week&staff=#{one.person.id}"},
          {"list", "&view=list"},
          {"next", "&view=day"},
          {"spaces", "&grouping=spaces"}
        ] do
      sample(key, fn ->
        render_patch(v, root <> "/journal?day=#{Date.add(s.day, 1)}")
        QueryProbe.capture(fn -> render_patch(v, path <> query) end)
      end)
    end

    render_patch(v, path)

    sample("notify", fn ->
      QueryProbe.capture(fn ->
        send(v.pid, {:notification, :journal_schedule, %{"org" => o}})
        render(v)
      end)
    end)

    for {label, url} <- [
          {"visit", "/panel/companies/#{o}/visits/#{one.id}?day=#{s.day}"},
          {"work12", root <> "/work-schedule"},
          {"groups", root <> "/groups"},
          {"overview", root <> "/day-overview"},
          {"clients", OperationsNavigation.path(o, :clients, b)},
          {"team", "/panel/companies/#{o}/network/team"},
          {"catalog", "/panel/companies/#{o}/network/services"}
        ] do
      page = open_page(label, conn, url)

      IO.puts(
        "title #{label} #{page |> element("h1") |> render() |> String.replace(~r/<[^>]*>/, "") |> String.trim() |> String.slice(0, 55)}"
      )
    end

    worker = account("Teacher")
    grant(s.owner, s.org, worker, :performer, [s.branch])
    {:ok, _} = Ritmica.Catalog.link_performer_account(s.owner.id, o, one.person.id, worker.id)
    own = open_page("performer", staff_conn(worker, "teacher@example.test"), path)
    assert has_element?(own, "h1", "Расписание")
    assert {:ok, [%{booking: %{id: id}}]} = Scheduling.journal(worker.id, o, b, s.day, :day, %{})
    assert id == one.id

    for {key, fun} <- [
          {"journal", fn -> Scheduling.journal(s.owner.id, o, b, s.day, :day, %{}) end},
          {"free", fn -> Scheduling.Journal.free_windows(s.owner.id, o, b, s.day, 1, %{}) end}
        ] do
      {:ok, _} = sample(key, fn -> QueryProbe.capture(fun, self()) end)
    end
  end

  test "published form through the Phoenix endpoint" do
    alias Ritmica.Publication
    s = managed(:pro)
    p = populate(s, 1..12).person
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
    offer(g, p, s.branch)
    %{sessions: [_]} = series(g, p, [moment(s, ~T[14:00:00])], 4)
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
    week = Map.merge(base, %{week_start: s.day, service_id: s.service.id, performer_id: "any"})

    for {label, args} <- [
          {"groups", base},
          {"week", week},
          {"time", Map.put(week, :starts_at, DateTime.to_iso8601(moment(s, ~T[12:00:00])))}
        ] do
      path = url <> "/availability?" <> URI.encode_query(Map.put(args, :view, label))

      response =
        sample("api-" <> label, fn -> QueryProbe.capture(fn -> get(build_conn(), path) end) end)

      data = json_response(response, 200)["data"]

      case label do
        "groups" -> assert [%{"remaining" => 4}] = data["sessions"]
        "week" -> assert length(data["times"]) > 0
        "time" -> assert length(data["options"]) == 12
      end
    end

    assert %{"data" => _} =
             sample("api-catalog", fn ->
               QueryProbe.capture(fn -> get(build_conn(), url <> "/catalog?format=compact") end)
             end)
             |> json_response(200)

    shift(s, p, %{day: Date.add(s.day, -1), weekday: nil})

    for {count, steps} <- [{1, []}, {30, List.duplicate(15, 29)}, {35, [10, 20, 25, 30, 45]}] do
      for {step, i} <- Enum.with_index(steps) do
        {:ok, service} =
          Ritmica.Catalog.create_service(a, o, %{
            name: "Service #{count}-#{i}",
            category_id: s.service.category_id,
            duration_minutes: 30,
            booking_policy: %{"booking_step_minutes" => step}
          })

        offer(%{s | service: service}, p, s.branch)
      end

      response =
        sample("nearby#{count}", fn ->
          QueryProbe.capture(fn ->
            get(build_conn(), url <> "/availability?view=nearby&branch_id=#{s.branch.id}")
          end)
        end)

      data = json_response(response, 200)["data"]
      assert length(data[to_string(p.id)]) == 3
    end
  end

  for mode <- [:legacy, :pro, :master] do
    @mode mode
    test "daily and weekly reads for #{mode}" do
      s =
        if @mode == :legacy do
          s = provisioned_studio("audit-classic")
          public!(s)
          s
        else
          managed(@mode)
        end

      for range <- if(@mode == :master, do: [1..1], else: [1..1, 2..12]) do
        populate(s, range)
        label = "#{@mode}#{range.last}"

        week = fn ->
          OrganizationStorage.run(s.org.id, fn ->
            BookingWeek.read(s.org.id, s.branch.id, s.service.id, :any, s.day, s.day, nil)
          end)
        end

        {{:ok, first}, _, cold} = QueryProbe.capture(week, self())
        IO.puts("first #{label} #{length(cold)}")
        {:ok, ^first} = sample(label <> "-week", fn -> QueryProbe.capture(week, self()) end)

        {:ok, %{slots: slots}} =
          sample(label <> "-day", fn ->
            QueryProbe.capture(
              fn ->
                Scheduling.public_availability(
                  s.org.slug,
                  s.branch.id,
                  s.service.id,
                  s.day,
                  :any,
                  :classic
                )
              end,
              self()
            )
          end)

        assert slots != []
        IO.puts("slots #{label} #{length(slots)}")
      end
    end
  end

  test "write amplification when an existing projection is invalidated twice" do
    s = provisioned_studio("audit-invalidation")
    public!(s)
    for i <- 1..12, do: shift(s, performer(s, "Trainer #{i}"))

    {:ok, _} =
      OrganizationStorage.run(s.org.id, fn ->
        BookingWeek.read(s.org.id, s.branch.id, s.service.id, :any, s.day, s.day, nil)
      end)

    prefix = OrganizationStorage.studio_prefix(s.org.id)
    days = Repo.aggregate(Scheduling.Projection, :count, prefix: prefix)
    assert days == 12 * 9

    job_count = fn ->
      Repo.query!(
        "SELECT count(*) FROM public.oban_jobs WHERE worker = 'Ritmica.Scheduling.Projection' AND args->>'organization_id'=$1",
        [to_string(s.org.id)]
      ).rows
      |> hd()
      |> hd()
    end

    for zone <- ["Asia/Yekaterinburg", "Europe/Moscow"] do
      before = job_count.()

      {{:ok, _}, ms, qs} =
        QueryProbe.capture(
          fn ->
            Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{time_zone: zone})
          end,
          self()
        )

      added = job_count.() - before
      IO.inspect({days, added, length(qs), ms}, label: "invalidation")
      assert added == days
    end
  end

  defp managed(mode) do
    s = provisioned_studio("audit-#{mode}", mode)
    public!(s)

    Repo.get!(Organizations.OwnerSetup, s.org.id)
    |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
    |> Repo.update!()

    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Тестовая 1",
        opening_hours: %{
          "days" => Enum.map(1..7, &to_string/1),
          "from" => "08:00",
          "to" => "22:00"
        }
      })

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [
        :online_booking,
        :group_classes,
        :payments,
        :passes_and_gift_cards,
        :crm
      ])

    s
  end

  defp populate(s, range) do
    if range.first == 1, do: shared_space!(s, 24)

    for i <- range do
      p = performer(s, "Staff #{i}")

      if s.org.mode == :master do
        rows = [
          %{
            kind: :open,
            service_ids: [s.service.id],
            performer_id: p.id,
            starts_at: moment(s, ~T[08:00:00]),
            ends_at: moment(s, ~T[20:00:00])
          }
        ]

        {:ok, plan} = Scheduling.Windows.preview(s.owner.id, s.org.id, s.branch.id, rows)

        {:ok, [_]} =
          Scheduling.Windows.apply(s.owner.id, s.org.id, s.branch.id, rows, plan, "manual-#{i}")
      else
        shift(s, p, %{day: s.day, weekday: nil})
      end

      {:ok, [id]} =
        Bookings.book(s.owner.id, s.org.id, "visit-#{i}", s.customer.id, [
          selection(s, moment(s, ~T[10:00:00]), p)
        ])

      %{person: p, id: id}
    end
    |> hd()
  end

  defp open_page(key, conn, path) do
    sample(key, fn ->
      {response, t1, a} = QueryProbe.capture(fn -> get(conn, path) end)
      {{:ok, v, _}, t2, b} = QueryProbe.capture(fn -> live(response) end)
      {v, t1 + t2, a ++ b, length(a)}
    end)
  end

  defp sample(key, fun) do
    fun.()

    runs =
      for _ <- 1..31 do
        case fun.() do
          {result, ms, qs} -> {ms, result, qs, 0}
          {result, ms, qs, http} -> {ms, result, qs, http}
        end
      end

    sorted = Enum.sort_by(runs, &elem(&1, 0))
    {ms, result, qs, http} = Enum.at(sorted, 15)
    p95 = elem(Enum.at(sorted, 29), 0)

    sources =
      Enum.frequencies_by(qs, fn q ->
        cond do
          q.sql =~ "set_config(" ->
            "audit_config"

          q.sql =~ "operator_digest" and QueryProbe.source(q) == "workplace_sessions" and
              not String.contains?(q.sql, "expires_at") ->
            "audit_actor"

          true ->
            QueryProbe.source(q)
        end
      end)

    selects = Enum.count(qs, &String.starts_with?(&1.sql, "SELECT"))
    tx = Enum.count(qs, &Regex.match?(~r/^(begin|commit|rollback|savepoint|release)/i, &1.sql))
    repeated = length(qs) - length(Enum.uniq_by(qs, &{&1.sql, &1.params}))

    IO.puts(
      Enum.join(
        [
          "probe",
          key,
          http,
          length(qs) - http,
          selects,
          tx,
          repeated,
          Enum.sum_by(qs, & &1.rows),
          Float.round(ms, 2),
          Float.round(Enum.sum_by(qs, & &1.db), 2),
          Float.round(p95, 2),
          Float.round(Enum.sum_by(qs, & &1.pool), 2),
          Enum.count(
            qs,
            &Regex.match?(~r/FOR (NO KEY UPDATE|UPDATE|SHARE)|pg_advisory_xact_lock/i, &1.sql)
          )
        ],
        " "
      )
    )

    if key in [
         "nearby30",
         "nearby35",
         "api-week",
         "api-groups",
         "performer",
         "empty",
         "pro12",
         "notify",
         "visit",
         "pro12-week",
         "legacy12-week",
         "pro12-day"
       ] do
      IO.puts("sources #{key} " <> Jason.encode!(sources))
    end

    result
  end
end
