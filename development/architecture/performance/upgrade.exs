# Standalone release rehearsal on an ephemeral database, never the connected database.
alias Ritmica.{Certificates, Organizations, Passes, Repo}
import Ritmica.SchedulingFixtures

:test = Mix.env()
"ritmica_test" = Repo.config()[:database]
suffix = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

opts =
  Keyword.merge(Repo.config(),
    database: "ritmica_acceptance_#{suffix}",
    pool: DBConnection.ConnectionPool,
    pool_size: 4
  )

adapter = Repo.__adapter__()
:ok = adapter.storage_up(opts)

try do
  {:ok, repo} = Repo.start_link(Keyword.put(opts, :name, nil))
  previous = Repo.put_dynamic_repo(repo)

  try do
    Ecto.Migrator.run(Repo, :up, to: 20_261_217_000_600, log: false)
    s = studio("upgrade-ledger")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:payments, :passes_and_gift_cards])

    issue = fn ->
      {:ok, pass} = Passes.issue(a, o, "pass", s.customer.id, %{visits: 5})

      {:ok, card} =
        Certificates.issue(a, o, "cert", s.customer.id, 1000, "RUB", %{
          expires_on: nil,
          partial: true,
          combine: true
        })

      {pass.id, card.id}
    end

    ids = issue.()

    snapshot = fn ->
      for table <- ~w(visit_passes pass_entries gift_certificates certificate_entries) do
        rows = Repo.query!("SELECT * FROM public.#{table} ORDER BY id").rows
        [_ | _] = rows
        rows
      end
    end

    before = snapshot.()
    [20_261_217_000_700] = Ecto.Migrator.run(Repo, :up, all: true, log: false)
    ^before = snapshot.()
    [] = Ecto.Migrator.run(Repo, :up, all: true, log: false)
    ^ids = issue.()
    ^before = snapshot.()
    IO.puts("v20 -> v21: four nonempty tables identical after upgrade, rerun and replay")
  after
    Repo.put_dynamic_repo(previous)
    Supervisor.stop(repo)
  end
after
  :ok = adapter.storage_down(opts)
end
