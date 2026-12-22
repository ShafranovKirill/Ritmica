import Ritmica.SchedulingFixtures
alias Ritmica.Repo
config = Application.fetch_env!(:ritmica, Repo)
"127.0.0.1" = config[:hostname]
"ritmica_test" = config[:database]
true = config[:port] > 1024 and config[:port] != 5432
:test = Mix.env()
Application.put_env(:ritmica, Repo, Keyword.put(config, :pool, DBConnection.ConnectionPool))
Mix.Task.run("app.start")
s = studio("release-#{System.unique_integer([:positive])}-#{System.system_time(:second)}")
s = Ritmica.ReadProfile.setup_studio(s)

{:ok, _} =
  Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll, :payments])

p = performer(s)
shift(s, p)
{:ok, _} = Ritmica.Scheduling.Projection.register_day(s.org.id, s.branch.id, p.id, s.day)
d = Repo.get_by!(Ritmica.Scheduling.Projection, organization_id: s.org.id)

IO.puts(
  Enum.join(
    [
      s.org.id,
      s.owner.id,
      d.id,
      d.revision,
      s.day,
      s.branch.id,
      p.id,
      s.service.id,
      s.customer.id
    ],
    " "
  )
)
