unless Mix.env() == :test, do: raise("Use MIX_ENV=test")

defmodule RelationsProfile do
  import Ritmica.SchedulingFixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Catalog, CRM, Customers, Organizations, Repo, Spaces, TestFixtures}
  alias RitmicaWeb.StudioLive.CatalogSection.CatalogRead
  @event [:ritmica, :repo, :query]
  @warm 5
  @reps 40

  @groups [:a, :s, :p, :c]

  def observe_relation(event) do
    Process.put(:operations, [event | Process.get(:operations, [])])
  end

  @routes %{
    "A1" => [:service_assignments],
    "A2" => [:location_services],
    "A3" => [:performer_assignments],
    "A4" => [:location_performers],
    "S1" => [:network_spaces, :network_explicit_services],
    "S2" => [:location_spaces, :explicit_services],
    "S3" => [:location_spaces, :explicit_services],
    "P1" => [:service_placements, :service_performers],
    "P2" => [:local_placements, :local_service_performers],
    "P3" => [:location_offerings],
    "C1" => [:company_segments],
    "C2" => [:segment_customers],
    "C3" => [:segment_customers],
    "C4" => [:segment_customers_by_name]
  }

  defp expected("D1"), do: [:account_companies]
  defp expected(key) when key in ["D2", "D3"], do: [:account_company, :member_locations]

  defp expected("D4"),
    do: [:account_company, :team_members, :team_invitations, :member_grants, :invite_grants]

  defp expected("D5"), do: [:account_company, :company_memberships]
  defp expected("D6"), do: [:operator_locations]
  defp expected("D7"), do: [:operator_company]

  defp expected(key) when key in ["D8", "D9"],
    do: [:account_company, :account_location, :visible_customers]

  defp expected("W1"), do: @routes["A1"] ++ @routes["S1"]
  defp expected("W2"), do: expected("W1") ++ @routes["P1"]
  defp expected("W3"), do: expected("W1")
  defp expected("W4"), do: @routes["S2"] ++ @routes["A4"] ++ @routes["P3"]
  defp expected("W5"), do: expected("W4") ++ @routes["P2"]
  defp expected(key), do: Map.fetch!(@routes, key)

  defp group(name)
       when name in [
              :service_assignments,
              :performer_assignments,
              :location_services,
              :location_performers
            ],
       do: :a

  defp group(name)
       when name in [
              :network_spaces,
              :network_explicit_services,
              :location_spaces,
              :explicit_services
            ],
       do: :s

  defp group(name)
       when name in [:company_segments, :segment_customers, :segment_customers_by_name], do: :c

  defp group(_), do: :p

  defp assert_route!("G" <> _ = key, groups, events) do
    required = %{
      "G1" => {:campaigns, :live_audience},
      "G2" => {:campaigns, :saved_audience},
      "G3" => {:delivery, :notification_rules},
      "G4" => {:delivery, :deliveries},
      "G5" => {:reports, :report_locations},
      "G6" => {:audit, :organization_events},
      "G7" => {:operations, :unsettled_payment},
      "G8" => {:reports, :import_files},
      "G9" => {:network, :customers},
      "G10" => {:delivery, :operator_integrations}
    }

    seen =
      for %{key: {owner, _} = name, version: 1, result: :ok} <- events,
          owner in [:campaigns, :delivery, :reports, :audit, :operations, :network],
          do: name

    unless if(:g in groups, do: Map.fetch!(required, key) in seen, else: seen == []),
      do: raise("wrong service route #{key}: #{inspect(seen)}")
  end

  defp assert_route!("M" <> _ = key, groups, events) do
    seen = for %{key: {:money, name}, version: 1} <- events, do: name

    required =
      case key do
        "M1" -> [:cash_entries]
        "M2" -> [:attempt_shares, :share_decisions, :share_receipts, :share_refunds]
        "M3" -> [:allocated_bookings, :payment_policies, :certificate_credits, :attempt_shares]
        "M4" -> [:attempt_shares]
        "M5" -> [:certificate_history]
      end

    correct = if :m in groups, do: Enum.all?(required, &(&1 in seen)), else: seen == []
    unless correct, do: raise("unexpected route #{key} #{inspect(seen)}")
    true = Enum.all?(events, &(&1.result == :ok))
  end

  defp assert_route!("V" <> _ = key, groups, events) do
    seen =
      for %{key: {owner, name}} <- events,
          owner in [:publication, :public, :visits, :visit_data],
          do: name

    required =
      case key do
        "V3" -> [:journal_bookings]
        "V4" -> [:editor_forms]
        "V5" -> [:calendar_owner, :calendar_bookings]
        "V6" -> [:schedule_rules, :schedule_windows, :busy_performers]
        _ -> [:live_version, :published_staff, :day_staff]
      end

    correct = if :v in groups, do: Enum.all?(required, &(&1 in seen)), else: seen == []

    if not correct or Enum.any?(events, &(&1.result != :ok)) or (groups == [] and events != []),
      do: raise("unexpected route #{key} #{inspect(seen)}")
  end

  defp assert_route!("D" <> _ = key, groups, events) do
    required = if :d in groups, do: expected(key), else: []
    seen = for %{key: {_, name}, version: 1, result: :ok} <- events, do: name

    unless MapSet.new(seen) == MapSet.new(required) and length(seen) == length(events),
      do: raise("wrong path #{key} #{inspect(groups)}: #{inspect(seen)}")
  end

  defp assert_route!(key, groups, events) do
    {people, events} =
      Enum.split_with(events, fn %{key: {owner, _}} ->
        owner in [:access, :identity, :setup, :organizations, :customers]
      end)

    if people != [] and (:d not in groups or Enum.any?(people, &(&1.result != :ok))),
      do: raise("unexpected access route #{key}")

    required =
      for name <- expected(key),
          group(name) in groups or
            (:services in groups and name in [:service_assignments, :location_services]),
          do: name

    seen = for %{key: {_, name}, version: 1, result: :ok} <- events, do: name

    unless MapSet.new(seen) == MapSet.new(required) and length(seen) == length(events),
      do: raise("wrong path #{key} #{inspect(groups)}: #{inspect(seen)}")
  end

  defp compare!(cases) do
    variants =
      for mask <- 0..15 do
        for {g, i} <- Enum.with_index(@groups), Bitwise.band(mask, Bitwise.bsl(1, i)) != 0, do: g
      end

    rollback = [
      [:g],
      @groups ++ [:d, :v, :m, :g],
      @groups ++ [:d, :v, :m],
      @groups ++ [:d, :v, :m, :g],
      [:m],
      @groups ++ [:d, :v, :m],
      [:v],
      @groups ++ [:d, :v],
      [:d],
      @groups ++ [:d],
      @groups,
      [:a, :s, :p],
      @groups,
      [:a, :s],
      [:s, :p],
      [:a, :p],
      []
    ]

    for {key, fun, _} <- cases do
      original = Ritmica.RelationRead.during([], nil, fun)

      for groups <- [[:services]] ++ variants ++ rollback do
        Process.delete(:operations)
        result = Ritmica.RelationRead.during(groups, &observe_relation/1, fun)
        unless result === original, do: raise("different #{key} for #{inspect(groups)}")
        ops = Process.delete(:operations) || []
        assert_route!(key, groups, ops)
      end
    end
  end

  def run do
    true = Repo.config()[:pool] == Sandbox
    Sandbox.mode(Repo, :manual)
    :ok = Sandbox.checkout(Repo, ownership_timeout: 600_000)

    try do
      [["ritmica_test", pg]] =
        Repo.query!("SELECT current_database(), current_setting('server_version')").rows

      :ok = :telemetry.attach(__MODULE__, @event, &__MODULE__.observe/4, self())
      smoke = System.get_env("RELATIONS_SMOKE") == "1"

      samples =
        for n <- [1, 10, 100], into: %{} do
          IO.puts(:stderr, "Relations N=#{n}")
          cases = scenarios(n)
          if System.get_env("RELATIONS_MATRIX") == "1", do: compare!(cases)
          runs = if smoke, do: 1, else: @warm + @reps

          rows = for i <- 1..runs, entry <- rotate(cases, i), do: measure(entry, n, i)

          values =
            rows
            |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
            |> Map.new(fn {key, all} ->
              {key, if(smoke, do: all, else: Enum.drop(all, @warm))}
            end)

          {n, values}
        end

      if smoke do
        check_sql!(samples)
        IO.puts("OK")
      else
        [path] = System.argv()

        write(path, pg, samples)
      end
    after
      :telemetry.detach(__MODULE__)
      Sandbox.checkin(Repo)
    end
  end

  defp measure({key, fun, check}, n, i) do
    Process.put(:metrics, {0, 0, 0, 0, 0})

    if System.get_env("RELATIONS_PLANS") &&
         key in ~w(A2 P3 W1 W3 W4 W5 C1 C2 C3 C4 D2 D4 D8 M1 M2 M3 M4 M5 G1 G2 G3 G4 G5 G6 G7 G8 G9 G10 V1 V2 V3 V4 V5 V6 V7) do
      Process.put(:statements, [])
    end

    Process.delete(:operations)
    {us, {:ok, value}} = :timer.tc(fun)
    observed = Process.delete(:operations) || []
    active = Enum.filter([:services, :g, :m, :v, :d | @groups], &Ritmica.RelationRead.enabled?/1)
    assert_route!(key, active, observed)

    if i > @warm do
      for event <- observed do
        {owner, name} = event.key
        label = Enum.join([owner, name, event.version, event.action, event.result], ".")

        Process.put(
          :durations,
          Map.update(
            Process.get(:durations, %{}),
            label,
            [event.duration_us],
            &[event.duration_us | &1]
          )
        )
      end
    end

    {queries, count, db, wait, decode} = Process.delete(:metrics)

    if statements = Process.delete(:statements) do
      bytes = :erlang.external_size(value)
      save_plans(key, n, Enum.reverse(statements), bytes)
      IO.puts("#{key} N=#{n} SQL=#{queries} rows=#{count} bytes=#{bytes}")
    end

    unless check.(value), do: raise("Unexpected result for #{key} at N=#{n}")
    {key, [us, queries, count, db, wait, decode]}
  end

  defp write(path, pg, samples) do
    timings =
      for {label, times} <- Process.get(:durations, %{}), into: %{} do
        {label, %{calls: length(times), total_us: Enum.sum(times), max_us: Enum.max(times)}}
      end

    File.write!(path <> ".operations", Jason.encode!(timings), [:exclusive])

    payload = %{
      postgres: pg,
      elixir: System.version(),
      otp: System.otp_release(),
      schedulers: System.schedulers_online(),
      warmup: @warm,
      repeats: @reps,
      columns: ~w(wall_us sql rows db_us queue_us decode_us),
      samples: samples
    }

    File.write!(path, [Jason.encode_to_iodata!(payload), "\n"], [:exclusive])
  end

  # Each worker owns a fixed variant. Serialize complete rotations on one
  # connection so both sides see identical IDs, query plans and pool load.
  def pair(order, target, prefix, index) do
    true = Repo.config()[:pool] == Sandbox
    Sandbox.mode(Repo, :manual)
    :ok = Sandbox.checkout(Repo, ownership_timeout: 600_000)

    [["ritmica_test", pg]] =
      Repo.query!("SELECT current_database(), current_setting('server_version')").rows

    workers =
      for variant <- order do
        groups = groups(variant, target)
        {:ok, pid} = Agent.start_link(fn -> %{} end)
        :ok = Sandbox.allow(Repo, self(), pid)
        :ok = :telemetry.attach(pid, @event, &__MODULE__.observe/4, pid)
        {pid, groups, "#{prefix}/#{variant}-#{index}.json"}
      end

    try do
      for n <- [1, 10, 100] do
        cases = scenarios(n)

        for i <- 1..(@warm + @reps), {pid, groups, _} <- workers do
          Agent.update(
            pid,
            fn samples ->
              Ritmica.RelationRead.during(groups, &__MODULE__.observe_relation/1, fn ->
                Enum.reduce(rotate(cases, i), samples, fn entry, acc ->
                  {key, row} = measure(entry, n, i)

                  if i > @warm do
                    Map.update(acc, n, %{key => [row]}, fn values ->
                      Map.update(values, key, [row], &(&1 ++ [row]))
                    end)
                  else
                    acc
                  end
                end)
              end)
            end,
            :infinity
          )
        end
      end

      for {pid, _, path} <- workers do
        Agent.get(pid, &write(path, pg, &1))
      end
    after
      for {pid, _, _} <- workers do
        :telemetry.detach(pid)
        Agent.stop(pid)
      end

      Sandbox.checkin(Repo)
    end
  end

  def groups("old", _), do: @groups ++ [:d, :v, :m]
  def groups("new", "service"), do: [:g]
  def groups("new", _), do: @groups ++ [:d, :v, :m, :g]

  def observe(_, times, meta, caller) when caller == self() do
    if metrics = Process.get(:metrics) do
      if statements = Process.get(:statements) do
        Process.put(:statements, [{meta.query, meta.params} | statements])
      end

      {sql, rows, db, wait, decode} = metrics

      count =
        case meta.result do
          {:ok, %{rows: list}} when is_list(list) -> length(list)
          _ -> 0
        end

      Process.put(
        :metrics,
        {sql + 1, rows + count, db + us(times, :query_time), wait + us(times, :queue_time),
         decode + us(times, :decode_time)}
      )
    end
  end

  def observe(_, _, _, _), do: :ok
  defp us(times, key), do: System.convert_time_unit(Map.get(times, key, 0), :native, :microsecond)

  defp check_sql!(samples) do
    keys = ~w(A1 A2 A3 A4 S1 S2 S3 P1 P2 P3 W1 W2 W3 W4 W5 C1 C2 C3 C4)
    budgets = [8, 9, 8, 9, 11, 11, 11, 9, 8, 9, 36, 46, 66, 48, 57, 12, 12, 12, 12]

    limits =
      case System.get_env("RELATIONS_SUITE") do
        "service-v1" ->
          Enum.zip(~w(G1 G2 G3 G4 G5 G6 G7 G8 G9 G10), [12, 10, 8, 8, 16, 8, 10, 16, 9, 6])

        "money-v1" ->
          Enum.zip(~w(M1 M2 M3 M4 M5), [10, 24, 29, 14, 13])

        "visits-v1" ->
          Enum.zip(~w(V1 V2 V3 V4 V5 V6 V7), [14, 15, 9, 16, 9, 8, 15])

        "people-v1" ->
          Enum.zip(~w(D1 D2 D3 D4 D5 D6 D7 D8 D9), [2, 9, 9, 11, 8, 7, 6, 9, 9])

        _ ->
          Enum.zip(keys, budgets)
      end

    for {key, budget} <- limits do
      counts =
        for size <- [1, 10, 100] do
          [[_, count | _]] = Map.fetch!(samples[size], key)
          count
        end

      unless counts == Enum.sort(counts, :desc) and hd(counts) <= budget do
        raise "#{key} SQL growth: #{inspect(counts)}, budget #{budget}"
      end
    end
  end

  defp save_plans(key, n, statements, bytes) do
    plans =
      for {sql, params} <- statements, String.starts_with?(sql, "SELECT") do
        result = Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> sql, params)
        %{query: sql, plan: result.rows}
      end

    true = plans != []
    path = Path.join(System.fetch_env!("RELATIONS_PLANS"), "#{key}-#{n}.json")
    report = %{calls: length(statements), plans: plans, result_bytes: bytes}
    File.write!(path, Jason.encode!(report))
  end

  defp rotate(cases, i) do
    {left, right} = Enum.split(cases, rem(i, length(cases)))
    right ++ left
  end

  defp scenarios(n) do
    case System.get_env("RELATIONS_SUITE") do
      "service-v1" -> service(n)
      "money-v1" -> money(n)
      "visits-v1" -> visits(n)
      "people-v1" -> people(n)
      _ -> catalog(n)
    end
  end

  defmodule LocalAdapter do
    def send(_, _), do: raise("unexpected dispatch during profile")
  end

  defp service(n) do
    Application.put_env(:ritmica, :notification_adapter, LocalAdapter)
    alias Ritmica.{Audit, Campaigns, DataExchange, Notifications, Operations, Reports}
    s = studio("service-#{n}")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm, :reports_and_payroll])
    {:ok, _} = Notifications.configure(a, o, :campaign, :sms, true)

    for i <- 1..n do
      customer =
        if i == 1 do
          s.customer
        else
          {:ok, row} =
            Customers.create(a, o, b, %{
              name: "Client #{i}",
              phone: "+7998" <> String.pad_leading(to_string(i), 7, "0")
            })

          row
        end

      {:ok, _} =
        Customers.record_consent(a, o, customer.id, %{
          purpose: "marketing",
          policy_version: "1",
          granted: true
        })
    end

    Repo.query!("ANALYZE customers")
    {:ok, seg} = CRM.save_segment(a, o, "Live", %{"stage" => "new"})
    {:ok, id} = Campaigns.start(a, o, "profile", seg.id, :sms, "Hello")
    {:ok, bytes} = DataExchange.workbook(:customers, [["First", "+79990001122"]])
    {:ok, file} = DataExchange.import_file(a, o, b, :customers, bytes)
    now = DateTime.utc_now()

    preview = fn ->
      {:ok, value} = Campaigns.preview(a, o, seg.id, :sms, "Hello")
      {:ok, Map.delete(value, :captured_at)}
    end

    [
      {"G1", preview, &(length(&1.rows) == n)},
      {"G2", fn -> Campaigns.results(a, o, id) end, &(length(&1) == n)},
      {"G3", fn -> Notifications.list_rules(a, o) end, &(&1 != [])},
      {"G4", fn -> Notifications.list_deliveries(a, o) end, &(&1 == [])},
      {"G5", fn -> Reports.branch(a, o, b, s.day, s.day) end, &is_map/1},
      {"G6", fn -> Audit.list_for_organization(a, o) end, &(&1 != [])},
      {"G7", fn -> Operations.company_snapshot(o, now) end, &(&1.organization_id == o)},
      {"G8", fn -> DataExchange.import_result(a, o, file) end, &is_map/1},
      {"G9", fn -> Ritmica.NetworkRecords.list(a, o, :customers, %{}) end, &(&1.total == n)},
      {"G10", fn -> Ritmica.PlatformIntegrations.status(s.operator.id) end, &is_list/1}
    ]
  end

  defp money(n) do
    alias Ritmica.{Bookings, Certificates, Payments}
    alias Ritmica.Payments.CashEntry

    s = studio("money-#{n}")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:payments, :passes_and_gift_cards])
    trainer = performer(s)
    shift(s, trainer)

    [paid, unpaid] =
      for t <- [~T[10:00:00], ~T[12:00:00]] do
        {:ok, [id]} =
          Bookings.book(a, o, "visit-#{t}", s.customer.id, [selection(s, moment(s, t), trainer)])

        id
      end

    repeat = fn -> Payments.charge(a, o, "paid", [paid], :cash) end
    {:ok, attempt} = repeat.()
    id = Repo.get_by!(Payments.Attempt, reference: attempt.payment_reference).id
    entry = Repo.get_by!(CashEntry, attempt_id: id)

    for _ <- 2..n//1 do
      fields = Map.take(entry, CashEntry.__schema__(:fields) -- [:id, :reference])
      Repo.insert!(struct!(%CashEntry{reference: Ecto.UUID.generate()}, fields))
    end

    {:ok, card} =
      Certificates.issue(a, o, "gift", s.customer.id, 200_000, "RUB", %{
        expires_on: s.day,
        partial: true,
        combine: true,
        maximum_minor: 100_000
      })

    charge = fn ->
      {:error, {:posted, status}} =
        Repo.transaction(fn ->
          {:ok, payment} = Payments.charge(a, o, "new", [unpaid], :cash)
          Repo.rollback({:posted, payment.status})
        end)

      {:ok, status}
    end

    [
      {"M1", fn -> Payments.journal(a, o, b) end, fn rows -> length(rows) == n end},
      {"M2", fn -> Payments.operation_details(a, o, b, id) end,
       fn row -> length(row.entries) == 1 end},
      {"M3", charge, &(&1 == :succeeded)},
      {"M4", repeat, &(&1 == attempt)},
      {"M5", fn -> Certificates.history(a, o, card.id) end, &(&1.entries != [])}
    ]
  end

  defp visits(n) do
    alias Ritmica.{CalendarFeed, Publication, ReadProfile}
    alias Ritmica.Scheduling.{AvailabilityBuild, Calendar, Journal, Scope}

    [master, pro] =
      for mode <- [:master, :pro] do
        s = ReadProfile.managed(mode, "visits-#{mode}-#{n}")
        ReadProfile.publish(s)
        first = ReadProfile.populate(s, 1..1)

        ids =
          if mode == :pro and n > 1 do
            shared_space!(s, 100)
            [first.person.id | for(i <- 2..n, do: ReadProfile.populate(s, i..i).person.id)]
          else
            [first.person.id]
          end

        Map.put(s, :ids, ids)
      end

    a = pro.owner.id
    o = pro.org.id
    b = pro.branch.id
    {:ok, url} = CalendarFeed.issue(a, o)
    token = Path.basename(url, ".ics")

    day = fn s, date ->
      params = %{
        "branch_id" => to_string(s.branch.id),
        "service_id" => to_string(s.service.id),
        "date" => to_string(date)
      }

      Ritmica.PublicBooking.availability({s.org.slug, {:slug, "day"}, nil}, params)
    end

    background = fn ->
      Ritmica.OrganizationStorage.run(o, fn ->
        with {:ok, location} <- Scope.branch(:system, o, b, :read) do
          facts = Calendar.period_facts(location, pro.ids, Date.range(pro.day, pro.day), 0)
          {:ok, AvailabilityBuild.calculate(facts)}
        end
      end)
    end

    [
      {"V1", fn -> day.(master, master.day) end, fn v -> length(v.slots) == 38 end},
      {"V2", fn -> day.(pro, pro.day) end, fn v -> length(v.slots) == 38 * n end},
      {"V3", fn -> Journal.list(a, o, b, pro.day, :day) end, fn v -> length(v) == n end},
      {"V4", fn -> Publication.preview(a, o) end, fn v -> is_integer(v.revision) end},
      {"V5", fn -> CalendarFeed.render(token) end,
       fn v -> length(:binary.matches(v, "BEGIN:VEVENT")) == n end},
      {"V6", background, fn v -> map_size(v) == n end},
      {"V7", fn -> day.(pro, Date.add(pro.day, 1)) end, fn v -> v.slots == [] end}
    ]
  end

  defp people(n) do
    s = provisioned_studio("people-#{n}")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    op = s.operator.id
    admin = TestFixtures.account()
    TestFixtures.grant(s.owner, s.org, admin, :admin, [s.branch])

    for i <- 2..n//1 do
      branch = TestFixtures.add_branch(s, "Office #{i}")
      TestFixtures.grant(s.owner, s.org, TestFixtures.account(), :admin, [branch])

      {:ok, _} =
        Customers.create(a, o, b, %{
          name: "Client #{i}",
          phone: "+7998" <> String.pad_leading(to_string(i), 7, "0")
        })
    end

    many = fn rows -> length(rows) == n end
    one = fn rows -> length(rows) == 1 end

    [
      {"D1", fn -> Organizations.list_for_account(admin.id) end, one},
      {"D2", fn -> Organizations.list_branches(a, o) end, many},
      {"D3", fn -> Organizations.list_branches(admin.id, o) end, one},
      {"D4", fn -> Ritmica.Identity.team_directory(a, o) end,
       fn v -> length(v.members) == n + 1 end},
      {"D5", fn -> Ritmica.Identity.list_memberships(a, o) end, fn v -> length(v) == n + 1 end},
      {"D6", fn -> Organizations.branches_for_operator(op, o) end, many},
      {"D7", fn -> Organizations.get_for_operator(op, o) end, fn v -> v.id == o end},
      {"D8", fn -> Customers.search(a, o, b, {:name, "Client"}, 100, 0) end,
       fn v -> many.(v.rows) end},
      {"D9", fn -> Customers.search(a, o, b, {:name, "absent"}, 100, 0) end,
       fn v -> v.rows == [] end}
    ]
  end

  defp catalog(n) do
    s = provisioned_studio("relations-#{n}")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id
    second = TestFixtures.add_branch(s)
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])

    ids =
      for i <- 1..n do
        service =
          if i == 1 do
            s.service
          else
            {:ok, _} =
              Customers.create(a, o, b, %{
                name: "Client #{i}",
                phone: "+7998" <> String.pad_leading(to_string(i), 7, "0")
              })

            {:ok, item} =
              Catalog.create_service(a, o, %{name: "Service #{i}", duration_minutes: 30})

            item
          end

        {:ok, _} =
          Catalog.replace_assignments(a, o, :service, service.id, [b, second.id], :any, nil)

        performer(%{s | service: service}, "Person #{i}")
        service.id
      end

    {:ok, [room]} = Spaces.list_spaces(a, o, second.id)

    {:ok, _} =
      Organizations.update_branch(a, o, second.id, %{
        "spaces" => [%{"id" => room.id, "service_mode" => "selected", "service_ids" => ids}]
      })

    {:ok, seg} = CRM.create_segment(a, o, "New", "", %{"stage" => "new"}, true)
    {:ok, live} = CRM.save_segment(a, o, "Live", %{"stage" => "new"})
    sid = s.service.id
    info = %{"service_info" => to_string(sid)}
    editor = %{"service" => to_string(sid)}
    page = fn v -> v.total == n and length(v.rows) == min(n, 20) end
    many = fn v -> length(v) == n end
    places = fn v -> length(v[b].people) == 1 and v[b].staff_readable end
    network = fn v -> map_size(v.assignments) == n and length(v.filtered) == n end
    local = fn v -> length(v.performers) == n and length(v.offerings) == n end

    [
      {"A1", fn -> Catalog.assignments(a, o, :service) end,
       fn m ->
         map_size(m) == n and Enum.all?(ids, &(Enum.sort(m[&1]) == Enum.sort([b, second.id])))
       end},
      {"A2", fn -> Catalog.branch_service_definitions(a, o, b) end, many},
      {"A3", fn -> Catalog.performer_assignments(a, o) end,
       fn m -> map_size(m) == n and Enum.all?(Map.values(m), &(&1 == [b])) end},
      {"A4", fn -> Catalog.branch_performers(a, o, b) end, many},
      {"S1", fn -> Catalog.service_space_options(a, o, :network) end,
       fn v ->
         hd(v.options[b]).all_services and
           Enum.sort(hd(v.options[second.id]).service_ids) == Enum.sort(ids)
       end},
      {"S2", fn -> Catalog.service_space_options(a, o, b) end,
       fn v -> hd(v.options[b]).all_services end},
      {"S3", fn -> Catalog.service_space_options(a, o, second.id) end,
       fn v ->
         not hd(v.options[second.id]).all_services and
           length(hd(v.options[second.id]).service_ids) == n
       end},
      {"P1", fn -> Catalog.service_placements(a, o, sid, :network) end,
       fn v -> map_size(v) == 2 and places.(v) end},
      {"P2", fn -> Catalog.service_placements(a, o, sid, b) end,
       fn v -> map_size(v) == 1 and places.(v) end},
      {"P3", fn -> Catalog.list_offerings(a, o, b) end, many},
      {"W1", fn -> CatalogRead.load_network(a, o, %{}, nil) end,
       fn v -> network.(v) and v.staff == [] and v.pass_types == [] and is_nil(v.card) end},
      {"W2", fn -> CatalogRead.load_network(a, o, info, nil) end,
       fn v -> network.(v) and places.(v.card) end},
      {"W3", fn -> CatalogRead.load_network(a, o, editor, nil) end,
       fn v -> network.(v) and v.staff != [] and is_nil(v.card) end},
      {"W4", fn -> CatalogRead.load_branch(a, o, s.branch, %{}) end, local},
      {"W5", fn -> CatalogRead.load_branch(a, o, s.branch, info) end,
       fn v -> local.(v) and places.(v.card) end},
      {"C1", fn -> CRM.segment_directory(a, o) end, fn v -> v.counts[seg.id] == n end},
      {"C2", fn -> CRM.segment_members(a, o, seg.id, 20, 0) end, page},
      {"C3", fn -> CRM.segment_members(a, o, live.id, 20, 0) end, page},
      {"C4", fn -> CRM.segment_members(a, o, seg.id, 20, 0, :name, "Client") end,
       fn v -> page.(v) and v.matched == n end}
    ]
  end
end

target = System.get_env("RELATIONS_TARGET")

case System.argv() do
  ["pair", prefix, index, first, second] ->
    RelationsProfile.pair([first, second], target, prefix, index)

  _ ->
    groups = RelationsProfile.groups(System.get_env("RELATIONS_VARIANT", "old"), target)

    Ritmica.RelationRead.during(
      groups,
      &RelationsProfile.observe_relation/1,
      &RelationsProfile.run/0
    )
end
