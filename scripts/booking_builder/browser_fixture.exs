# Use an isolated, migrated development database.
Application.put_env(
  :ritmica,
  RitmicaWeb.Endpoint,
  Keyword.put(Application.fetch_env!(:ritmica, RitmicaWeb.Endpoint), :server, false)
)

{:ok, _} = Application.ensure_all_started(:ritmica)
import Ritmica.SchedulingFixtures
import Ritmica.TestFixtures, only: [add_branch: 2, publish_site: 3]
alias Ritmica.{Catalog, Publication, Repo}

Application.put_env(:ritmica, :site_address_verifier, Ritmica.TestSiteAddressVerifier)
s = studio(System.get_env("BOOKING_BROWSER_SLUG", "builder-browser"))
public!(s)
branch = Repo.update!(Ecto.Changeset.change(s.branch, name: "Арбат", address: "Арбат, 14"))
s = %{s | branch: branch}

{:ok, service} =
  Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
    name: "Массаж",
    public_description: "Расслабляющий массаж"
  })

s = %{s | service: service}
anna = performer(s, "Анна")
ira = performer(s, "Ира")
performer(s, "Олег")

{:ok, _} =
  Catalog.update_performer(s.owner.id, s.org.id, anna.id, %{
    public_description: "Работает с мышечным напряжением"
  })

offer(s, anna, branch, %{price_minor: 300_000, duration_minutes: 60, public: true})
offer(s, ira, branch, %{price_minor: 360_000, duration_minutes: 75, public: true})
shift(s, anna, %{day: s.day, weekday: nil})
shift(s, ira, %{day: s.day, weekday: nil})
second = add_branch(s, "Сокол")
offer(s, ira, second, %{price_minor: 410_000, duration_minutes: 75, public: true})
shift(s, ira, %{day: s.day, weekday: nil}, second)
{:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
{:ok, _} = publish_site(s.operator, s.owner, s.org)

{:ok, page} =
  Publication.create_form(s.owner.id, s.org.id, %{
    "name" => "Классика",
    "slug" => "classic",
    "type" => "classic",
    "branch_ids" => [branch.id, second.id]
  })

{:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.id, 1, nil)
{:ok, version} = Publication.publish(s.operator.id, s.org.id, page.id, 1, "classic", nil)

params = %{
  branch: branch.id,
  second: second.id,
  service: service.id,
  anna: anna.id,
  ira: ira.id,
  date: s.day,
  version: version.version,
  org: s.org.id,
  timestamp: moment(s, ~T[10:00:00]),
  slug: s.org.slug
}

IO.puts(Jason.encode!(params))
