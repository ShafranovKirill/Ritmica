if System.get_env("RELATIONS_PEOPLE") == "1" do
  Application.put_env(:ritmica, :test_relation_groups, [:a, :s, :p, :c, :d])
end

# Keep capacity in the ten-connection sandbox pool for work beyond test owners.
exclude = if System.get_env("RITMICA_BROWSER") == "1", do: [], else: [:browser]
ExUnit.start(max_cases: 8, exclude: exclude)
Ecto.Adapters.SQL.Sandbox.mode(Ritmica.Repo, :manual)

if report = System.get_env("RITMICA_TEST_REPORT") do
  ExUnit.after_suite(fn stats -> File.write!(report, :json.encode(stats)) end)
end
