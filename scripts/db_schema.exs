# Run through scripts/db_schema.sh on its disposable PostgreSQL instance only.
alias Ritmica.Repo

[tmp] = System.argv()
config = Repo.config()
true = Mix.env() == :test and config[:database] == "ritmica_test"

true =
  config[:hostname] == "127.0.0.1" and
    config[:port] == String.to_integer(System.fetch_env!("TBLS_TEST_PORT"))

{migration, version, counts} =
  Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
    [[0]] = Repo.query!("SELECT count(*) FROM platform.organization_routes").rows
    %{org: %{id: 1}} = Ritmica.TestFixtures.provisioned_business("schema-example")
    [[migration]] = Repo.query!("SELECT max(version) FROM public.schema_migrations").rows
    [[version]] = Repo.query!("SELECT max(version) FROM org_1.schema_migrations").rows

    [counts] =
      Repo.query!("""
      SELECT (SELECT count(*) FROM information_schema.tables
                WHERE table_schema IN ('public', 'platform', 'org_1')),
             (SELECT count(*) FROM pg_constraint WHERE contype = 'f'
                AND connamespace::regnamespace::text IN ('public', 'platform', 'org_1'))
      """).rows

    {migration, version, counts}
  end)

raw = Path.join(tmp, "schema.json")

dsn =
  "postgres://postgres:#{config[:password]}@127.0.0.1:#{config[:port]}/ritmica_test?sslmode=disable"

{_, 0} = System.cmd("tbls", ["out", "-t", "json", "-o", raw], env: [{"TBLS_DSN", dsn}])
data = raw |> File.read!() |> Jason.decode!()
tables = Enum.sort_by(data["tables"], & &1["name"])

relations =
  Enum.sort_by(
    data["relations"],
    &{&1["table"], &1["columns"], &1["parent_table"], &1["parent_columns"]}
  )

^counts = [length(tables), length(relations)]

# A portable tbls source without connection details, functions or PostgreSQL build strings.
rows =
  for table <- tables do
    for key <- ["constraints", "indexes", "triggers"], reduce: table do
      row -> Map.update(row, key, [], &Enum.sort_by(&1, fn entry -> entry["name"] end))
    end
  end

snapshot = %{"name" => "ritmica_test", "tables" => rows, "relations" => relations}
File.write!(raw, Jason.encode!(snapshot, pretty: true) <> "\n")

names = MapSet.new(tables, & &1["name"])

for %{"table" => source, "parent_table" => target} <- relations do
  true = MapSet.member?(names, source) and MapSet.member?(names, target)
end

IO.puts(
  "tbls: #{length(rows)} tables, #{length(relations)} foreign keys, migration #{migration}, studio v#{version}"
)
