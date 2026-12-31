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

  defp observe_relation(%{key: key, action: action, version: version, result: result}) do
    Process.put(:operations, [{key, version, action, result} | Process.get(:operations, [])])
  end

  defp compare!(cases) do
    variants = for mask <- 0..15 do
      for {g, i} <- Enum.with_index(@groups), Bitwise.band(mask, Bitwise.bsl(1, i)) != 0, do: g
    end
    for {key, fun, _} <- cases do
      original = Ritmica.RelationRead.during([], nil, fun)
      for groups <- variants ++ [[]] do
        Process.delete(:operations)
        result = Ritmica.RelationRead.during(groups, &observe_relation/1, fun)
        unless result === original, do: raise("different #{key} for #{inspect(groups)}")
        ops = Process.delete(:operations) || []
        seen = for {{owner, name}, 1, _, :ok} <- ops, uniq: true do
          case owner do
            :crm -> :c
            :spaces -> :s
            :catalog when name in [:service_assignments,:performer_assignments,:location_services,:location_performers] -> :a
            :catalog -> :p
          end
        end
        expected = case key do
          "A" <> _ -> [:a]
          "P" <> _ -> [:p]
          "C" <> _ -> [:c]
          "S" <> _ -> [:s]
          "W1" -> [:a,:s]
          "W3" -> [:a,:s]
          _ -> [:a,:s,:p]
        end
        unless MapSet.new(seen) == MapSet.intersection(MapSet.new(groups), MapSet.new(expected)), do: raise("wrong path #{key} #{inspect(groups)}: #{inspect(ops)}")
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

          rows =
            for i <- 1..runs, {key, fun, check} <- rotate(cases, i) do
              Process.put(:metrics, {0, 0, 0, 0, 0})
              if System.get_env("RELATIONS_PLANS") && key in ~w(A2 W3 W5) do
                Process.put(:statements, [])
              end

              Process.delete(:operations)
              {us, {:ok, value}} = :timer.tc(fun)
              observed = Process.delete(:operations) || []
              if (observed != []) != Ritmica.RelationRead.enabled?(:a), do: raise("wrong implementation #{key}")
              {queries, count, db, wait, decode} = Process.delete(:metrics)
              if statements = Process.delete(:statements) do
                save_plans(key, n, Enum.reverse(statements))
              end

              unless check.(value), do: raise("Unexpected result for #{key} at N=#{n}")
              {key, [us, queries, count, db, wait, decode]}
            end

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
    after
      :telemetry.detach(__MODULE__)
      Sandbox.checkin(Repo)
    end
  end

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

    for {key, budget} <- Enum.zip(keys, budgets) do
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

  defp save_plans(key, n, statements) do
    plans =
      for {sql, params} <- statements, String.starts_with?(sql, "SELECT") do
        result = Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> sql, params)
        %{query: sql, plan: result.rows}
      end

    true = plans != []
    path = Path.join(System.fetch_env!("RELATIONS_PLANS"), "#{key}-#{n}.json")
    File.write!(path, Jason.encode!(%{calls: length(statements), plans: plans}))
  end

  defp rotate(cases, i) do
    {left, right} = Enum.split(cases, rem(i, length(cases)))
    right ++ left
  end

  defp scenarios(n) do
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
      {"W1", fn -> CatalogRead.load_network(a, o, %{}, nil) end, network},
      {"W2", fn -> CatalogRead.load_network(a, o, info, nil) end,
       fn v -> network.(v) and places.(v.card) end},
      {"W3", fn -> CatalogRead.load_network(a, o, editor, nil) end,
       fn v -> network.(v) and v.staff != [] end},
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

groups = case System.get_env("RELATIONS_VARIANT", "old") do
  "new" -> [:a,:s,:p,:c]
  "old" -> []
end
Ritmica.RelationRead.during(groups, fn e ->
  Process.put(:operations, [{e.key, e.version, e.action, e.result} | Process.get(:operations, [])])
end, &RelationsProfile.run/0)
