defmodule Ritmica.MigrationCase do
  @moduledoc """
  Compile the migration history once per test VM. Each scenario still runs
  the real migrations against a newly created, independently owned database.
  """
  use ExUnit.CaseTemplate

  @migrations (for path <- Path.wildcard("priv/repo/migrations/**/*.exs") do
                 {version, "_" <> _} = Integer.parse(Path.basename(path))
                 [{module, _}] = Code.compile_file(path)
                 {version, module}
               end)

  setup context do
    if context[:database], do: start_database(), else: :ok
  end

  defp start_database do
    alias Ritmica.Repo
    adapter = Repo.__adapter__()
    suffix = :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)

    opts =
      Keyword.merge(Repo.config(),
        database: "ritmica_migration_test_#{suffix}",
        pool: DBConnection.ConnectionPool,
        pool_size: 4
      )

    assert :ok = adapter.storage_up(opts)
    on_exit(fn -> assert :ok = adapter.storage_down(opts) end)
    repo = start_supervised!({Repo, Keyword.put(opts, :name, nil)})
    Repo.put_dynamic_repo(repo)
    %{repo: repo, migrations: @migrations}
  end
end
