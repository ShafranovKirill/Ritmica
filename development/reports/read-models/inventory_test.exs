defmodule Ritmica.ReadInventoryTest do
  use Ritmica.DataCase, async: false

  test "inventory of platform, public and a newly provisioned studio" do
    assert Repo.config()[:database] == "ritmica_test"
    s = provisioned_business("inventory")
    prefix = Ritmica.OrganizationStorage.studio_prefix(s.org.id)

    owners =
      File.stream!("development/modularity/02/tables.txt")
      |> Map.new(fn line ->
        [owner, table] = String.split(line)
        {table, owner}
      end)

    storage =
      File.stream!("priv/organization_storage/tables.tsv")
      |> Map.new(fn line ->
        [name, layout, _] = String.split(line)
        {name, layout}
      end)

    tables = Jason.decode!(File.read!("docs/engineering/database/schema.json"))["tables"]
    snapshot = Map.new(tables, &{&1["name"], &1})
    %{rows: rows} = Repo.query!(File.read!(Path.join(__DIR__, "inventory.sql")), [prefix])
    assert Enum.sort(Map.keys(snapshot)) == Enum.map(rows, &hd/1) |> Enum.sort()

    assert Enum.sort(Map.keys(owners)) ==
             for([t | _] <- rows, not String.starts_with?(t, "org_1."), do: t) |> Enum.sort()

    entries =
      for [
            table,
            cols,
            pk,
            idx,
            fks,
            checks,
            triggers,
            invalid,
            unvalidated,
            missing,
            duplicates,
            shorter
          ] <- rows do
        [_, name] = String.split(table, ".")
        assert pk == 1
        assert invalid == 0
        assert cols == length(snapshot[table]["columns"])
        assert idx == length(snapshot[table]["indexes"] || [])
        owner = owners[table] || Map.fetch!(owners, "public." <> name)

        [
          table,
          owner,
          Map.fetch!(storage, name),
          cols,
          idx,
          fks,
          checks,
          triggers,
          unvalidated,
          missing,
          duplicates,
          shorter
        ]
      end

    for {schema, group} <- Enum.group_by(entries, fn [t | _] -> hd(String.split(t, ".")) end) do
      sums = for n <- 3..7, do: Enum.sum_by(group, &Enum.at(&1, n))

      flags =
        for n <- 8..11,
            do:
              Enum.sum_by(group, fn row ->
                length(String.split(Enum.at(row, n), ";", trim: true))
              end)

      IO.inspect({schema, length(group), sums, flags}, label: "inventory")
    end

    if System.get_env("WRITE_INVENTORY") == "1" do
      header =
        ~w(table owner storage columns indexes fk checks triggers not_valid fk_without_full_btree_prefix same_definition shorter_btree)

      File.write!(
        Path.join(__DIR__, "inventory.tsv"),
        Enum.map_join([header | entries], "", fn row ->
          Enum.map_join(row, "\t", fn v -> if v == "", do: "-", else: to_string(v) end) <> "\n"
        end)
      )
    end
  end
end
