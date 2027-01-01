Code.require_file("../../scripts/relation_inventory.exs", __DIR__)

defmodule Ritmica.RelixTest do
  use ExUnit.Case, async: true
  import Relix.Relations.ContractTest
  alias Relix.Relations
  alias Relix.Relations.{Direct, Generator, Manifest, Registry, Sets}
  alias Ritmica.RelixFixture.{Directory, Index, Links, People}
  alias Ritmica.RelationCursor

  @query %{key: {:sample, :members}, scope: :company}
  @key {:links, :links}
  @team {:team, 1}
  @empty {:team, 2}
  @rule %{kind: :rule}
  @snapshot %{kind: :snapshot, calculated_at: ~U[2026-12-31 00:00:00Z], revision: "a"}
  @ctx %{
    cursor_scope: %{actor: 1, permissions: [:view], company: 2, channel: :panel},
    allowed: true,
    origin: @rule
  }

  test "public reads agree through repeated names, batch continuations and empty pages" do
    {:ok, q} = Relations.lookup(Directory, @query.key)

    items = [
      %{target: {:person, 2}, fields: %{name: "Kim"}},
      %{target: {:person, 3}, fields: %{name: "Kim"}}
    ]

    cases = [{@team, @rule, items}, {@empty, @rule, []}]
    assert_reads(q, cases, &Relations.read(Directory, @ctx, @query, &1), {:person, 4})
    command = %{key: q.key, from: @team, to: {:person, 2}, action: {:attach, :preserve}}
    assert {:error, :unsupported_operation} = Direct.prepare(q, command)
  end

  test "complete sets need an independent oracle for swapped groups and dropped targets" do
    {:ok, q} = Relations.lookup(Index, @key)
    refs = [@team, @empty]
    targets = [{:person, 2}, {:person, 3}]
    expected = %{grouped: %{@team => targets, @empty => []}, union: targets}

    load = fn edges ->
      ctx = %{edges: edges, allowed: true}
      &Sets.load(Index, ctx, @key, &1, &2)
    end

    correct = [{@team, {:person, 2}}, {@team, {:person, 3}}]
    assert_sets(q, refs, expected, load.(correct))

    for bad <- [tl(correct), [{@empty, {:person, 2}}, {@empty, {:person, 3}}]] do
      assert {:ok, _} = load.(bad).(:grouped, refs)
      assert_raise ExUnit.AssertionError, fn -> assert_sets(q, refs, expected, load.(bad)) end
    end

    assert {:error, :forbidden} = Sets.load(Index, %{}, @key, :grouped, refs)
  end

  test "reader bounds, normalized references and filters" do
    id = "abcd1234-0000-4000-8000-000000000001"

    assert {:ok, {:external, ^id}} =
             Relations.reference(Directory, :external, {"external", String.upcase(id)})

    assert {:ok, %{value: 2}} = Directory.count(@ctx, @query, {"team", 1})

    assert {:ok, %{value: 0}} =
             Directory.count(@ctx, Map.put(@query, :filters, %{"active" => false}), @team)

    for filters <- [%{unknown: 1}, %{active: "true"}] do
      assert {:error, :invalid_input} =
               Directory.count(@ctx, Map.put(@query, :filters, filters), @team)
    end

    assert {:error, :invalid_input} = Directory.count(@ctx, @query, {:team, 0})
    assert {:error, :invalid_input} = Directory.page(@ctx, @query, @team, limit: 3)
    assert {:error, :invalid_input} = Directory.batch(@ctx, @query, List.duplicate(@team, 5))

    assert {:error, :unsupported_operation} =
             Relations.read(Directory, @ctx, @query, {:unknown, @team})

    assert {:error, :invalid_relation} = Relations.lookup(Index, @query.key)
  end

  test "rechecks grants, mode, snapshot revision and all caller dimensions" do
    {:ok, %{next: token}} = Directory.page(@ctx, @query, @team)

    for {field, value} <- [actor: 2, company: 1, channel: :public, permissions: []] do
      ctx = put_in(@ctx, [:cursor_scope, field], value)
      assert {:error, :invalid_cursor} = Directory.page(ctx, @query, @team, after: token)
    end

    assert {:error, :forbidden} =
             Directory.page(%{@ctx | allowed: false}, @query, @team, after: token)

    assert {:error, :invalid_cursor} = Directory.page(@ctx, @query, @empty, after: token)
    assert {:error, :invalid_cursor} = Directory.page(@ctx, @query, @team, after: "x" <> token)
    assert {:error, :invalid_cursor} = Directory.page(@ctx, @query, @team, after: 2)
    other = Map.put(@query, :filters, %{active: false})
    assert {:error, :invalid_cursor} = Directory.page(@ctx, other, @team, after: token)
    snap = %{@ctx | origin: @snapshot}
    assert {:error, :invalid_cursor} = Directory.page(snap, @query, @team, after: token)
    {:ok, %{next: next}} = Directory.page(snap, @query, @team)
    newer = %{snap | origin: %{@snapshot | revision: "b"}}
    assert {:error, :invalid_cursor} = Directory.page(newer, @query, @team, after: next)
  end

  test "encrypted positions expire and preserve the entire binding" do
    binding = %{version: 1, key: @query.key, order: [:name], projection: :card, traversal: :live}
    pos = %{binding: binding, origin: @rule, values: ["private-position", 3]}
    {:ok, token} = RelationCursor.encode(@ctx, binding, pos)
    refute token =~ "private-position"
    assert {:ok, ^pos} = RelationCursor.decode(@ctx, binding, token)

    for key <- Map.keys(binding) do
      assert :error = RelationCursor.decode(@ctx, Map.put(binding, key, :changed), token)
    end

    assert :error = RelationCursor.decode(%{}, binding, token)
    secret = Application.fetch_env!(:ritmica, :relation_cursor_secret)

    stale =
      Phoenix.Token.encrypt(secret, "ritmica.relations.cursor.v1", {@ctx.cursor_scope, pos},
        signed_at: System.system_time(:second) - 901
      )

    assert :error = RelationCursor.decode(@ctx, binding, stale)
  end

  test "provider inventory, extensibility and inverse compatibility" do
    assert :ok = Registry.check!(Directory, [People])
    assert :ok = Registry.check!(Index, [Links])

    assert_raise ArgumentError, ~r/unregistered provider/, fn ->
      Registry.check!(Directory, [People, Links])
    end

    assert_raise ArgumentError, ~r/export denied/, fn ->
      Registry.check!(Index, [Links], fn _, _, _ -> false end)
    end

    catalog = People.definitions()
    [first] = catalog.questions

    added = %{first | key: :other}
    extended = compile_fixture(Extended, %{catalog | questions: [first, added]})
    assert {:ok, %{value: 2}} = extended.count(@ctx, %{@query | key: {:sample, :other}}, @team)
    assert {:error, :invalid_relation} = Relations.lookup(Directory, {:sample, :other})

    assert_raise ArgumentError, ~r/incompatible inverse/, fn ->
      pair = [Map.put(first, :inverse, :other), Map.put(added, :inverse, :members)]
      compile_fixture(BadPair, %{catalog | questions: pair})
    end

    assert_raise ArgumentError, ~r/unknown operation/, fn ->
      unknown = %{first | operations: %{unknown: first.operations.page}}
      compile_fixture(BadAction, %{catalog | questions: [unknown]})
    end
  end

  # Compile each edited declaration through the same public macro and provider list.
  defp compile_fixture(variant, catalog) do
    provider = Module.concat([__MODULE__, variant, People])
    registry = Module.concat([__MODULE__, variant, Directory])

    Code.compile_quoted(
      quote do
        defmodule unquote(provider) do
          @behaviour Relix.Relations.Provider
          def definitions, do: unquote(Macro.escape(catalog))
          defdelegate read(ctx, req), to: Ritmica.RelixFixture.People
        end

        defmodule unquote(registry) do
          use Relix.Relations.Registry,
            providers: [sample: unquote(provider)],
            cursor: Ritmica.RelationCursor
        end
      end
    )

    registry
  end

  @tag :tmp_dir
  test "drift, removal and unversioned contract changes", %{tmp_dir: dir} do
    opts = [manifest: Path.join(dir, "sample.json"), markdown: Path.join(dir, "sample.md")]
    Generator.write!(Directory, opts)
    assert %{errors: []} = Generator.check(Directory, opts, opts[:manifest])
    File.write!(opts[:markdown], "edited")
    assert %{errors: [_]} = Generator.check(Directory, opts)
    assert File.read!(opts[:markdown]) == "edited"
    base = Manifest.encode(Directory)
    data = JSON.decode!(base)
    path = ["questions", "sample.members"]
    changed = put_in(data, path ++ ["policy"], "other")
    assert %{errors: [_]} = Manifest.compare(base, JSON.encode!(changed))
    previous = put_in(data, ["questions", "sample.previous"], get_in(data, path))

    assert %{errors: [_], changes: [%{kind: :removed}]} =
             Manifest.compare(JSON.encode!(previous), base)

    assert_raise ArgumentError, fn -> Generator.list(Index, "missing") end
  end

  test "working inventories reject missing owners, directions and forbidden dispatch" do
    entries = Keyword.drop(Mix.Project.config()[:relations], [:sample, :links])

    for owner <- Keyword.keys(entries) do
      assert_raise ArgumentError, ~r/missing or unexpected/, fn ->
        RelationInventory.production!(Keyword.delete(entries, owner))
      end

      entry = Keyword.fetch!(entries, owner)
      dir = entry[:registry]
      inventory = entry[:modules].()

      assert_raise ArgumentError, ~r/unregistered provider/, fn ->
        Registry.check!(dir, [People | inventory], entry[:allowed])
      end

      assert_raise ArgumentError, ~r/export denied/, fn ->
        Registry.check!(dir, inventory, fn _, _, _ -> false end)
      end

      manifest = Manifest.encode(dir)
      decoded = JSON.decode!(manifest)
      [key | _] = Map.keys(decoded["questions"])
      removed = update_in(decoded["questions"], &Map.delete(&1, key))

      if removed["questions"] == %{} do
        # A registry with one direction becomes an invalid empty manifest.
        assert_raise ArgumentError, ~r/format 1 JSON manifest/, fn ->
          Manifest.compare(manifest, JSON.encode!(removed))
        end
      else
        assert %{errors: [_ | _]} = Manifest.compare(manifest, JSON.encode!(removed))
      end
    end
  end
end
