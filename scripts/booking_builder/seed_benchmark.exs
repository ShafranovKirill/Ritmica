# Run against an isolated, migrated development database.
defmodule BookingBuilderBenchmarkSeed do
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures, only: [add_branch: 2, publish_site: 3]

  alias Ritmica.{Catalog, Organizations, Publication, Repo}
  alias Ritmica.Scheduling.Calendar

  def run do
    Application.put_env(:ritmica, :site_address_verifier, Ritmica.TestSiteAddressVerifier)
    Logger.configure(level: :warning)

    studios =
      for index <- 1..2 do
        s = studio("builder-bench-#{index}")
        public!(s)

        {:ok, _} =
          Organizations.set_blocks(s.operator.id, s.org.id, [:online_booking, :group_classes])

        branches = [s.branch, add_branch(s, "Вторая локация")]
        services = [s.service | seed_services(s)]
        metadata = Enum.map(branches, &seed_branch(s, &1, services))
        release(s)
        %{slug: s.org.slug, org: s.org.id, branches: metadata, service: s.service.id}
      end

    IO.puts(Jason.encode!(studios))
  end

  defp seed_services(s) do
    for index <- 2..50 do
      {:ok, service} =
        Catalog.create_service(s.owner.id, s.org.id, %{
          name: "Услуга #{index}",
          category_id: s.service.category_id,
          duration_minutes: 25 + rem(index, 9) * 5,
          buffer_before_minutes: 5,
          buffer_after_minutes: 10
        })

      service
    end
  end

  defp seed_branch(s, branch, services) do
    staff =
      for index <- 1..20 do
        person = performer(s, "Специалист #{branch.id}-#{index}", branch)

        for service <- tl(services) do
          {:ok, _} =
            Catalog.put_offering(s.owner.id, s.org.id, branch.id, person.id, service.id, %{
              price_minor: 100_000 + index * 1_000,
              public: true
            })
        end

        for weekday <- 1..6 do
          shift(s, person, %{weekday: weekday}, branch)
        end

        person
      end

    today = Calendar.local_date(DateTime.utc_now(), branch)
    history(s, branch, staff, today)
    group_day = Date.add(today, 9)
    [start] = Calendar.local_times(group_day, ~T[18:00:00], branch)
    series(%{s | branch: branch}, List.last(staff), [start])

    %{
      id: branch.id,
      writer: hd(staff).id,
      today: today,
      dates: Enum.map(0..8, &Date.add(today, &1 * 7)),
      zone: branch.time_zone
    }
  end

  defp history(s, branch, staff, today) do
    # Use real occupancy and visit tables with PostgreSQL's exclusion constraint.
    sql = """
    WITH slots AS (
      SELECT p AS performer_id, ($4::date - (n / 3) - 1) + time '08:00' +
        ((n % 3) * 120 + (p % 4) * 15) * interval '1 minute' AS starts_at
      FROM unnest($6::bigint[]) AS p CROSS JOIN generate_series(0, 249) n
    ), inserted AS (
      INSERT INTO performer_occupancies (organization_id, branch_id, performer_id, starts_at, ends_at, active)
      SELECT $1, $2, performer_id, starts_at, starts_at + interval '1 hour', true FROM slots
      RETURNING *
    )
    INSERT INTO bookings (organization_id, branch_id, service_id, customer_id, performer_id,
      occupancy_id, source, status, starts_at, ends_at, price_minor, currency, terms, inserted_at, updated_at)
    SELECT $1, $2, $3, $5, performer_id, id, 'staff', 'completed', starts_at + interval '15 minutes',
      ends_at - interval '15 minutes', 150000, 'RUB', '{}', timezone('UTC', now()), timezone('UTC', now())
    FROM inserted
    """

    %{num_rows: 5_000} =
      Repo.query!(sql, [
        s.org.id,
        branch.id,
        s.service.id,
        today,
        s.customer.id,
        Enum.map(staff, & &1.id)
      ])

    # A nonuniform busy patch in the week used by readers.
    Repo.query!(
      """
      INSERT INTO performer_occupancies (organization_id, branch_id, performer_id, starts_at, ends_at, active)
      SELECT $1, $2, p, ($3::date + d) + time '04:00' + (p % 3) * interval '1 hour',
        ($3::date + d) + time '07:00' + (p % 4) * interval '1 hour', true
      FROM unnest($4::bigint[]) AS p CROSS JOIN generate_series(0, 6) d
      """,
      [s.org.id, branch.id, today, staff |> Enum.slice(1, 15) |> Enum.map(& &1.id)]
    )
  end

  defp release(s) do
    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)

    {:ok, page} =
      Publication.create_form(s.owner.id, s.org.id, %{
        "name" => "Контрольная форма",
        "slug" => "classic",
        "type" => "classic"
      })

    {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.id, 1, nil)
    {:ok, _} = Publication.publish(s.operator.id, s.org.id, page.id, 1, "classic", nil)

    {:ok, custom} =
      Publication.create_form(s.owner.id, s.org.id, %{
        "name" => "Начать со времени",
        "slug" => "by-time",
        "type" => "custom"
      })

    individual =
      Ritmica.Publication.IndividualScenario.defaults()
      |> Map.merge(%{"format" => "steps", "order" => ~w(time service performer)})

    {:ok, _} =
      Publication.save_draft(s.owner.id, s.org.id, custom.id, %{"individual" => individual}, 1)

    {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, custom.id, 2, nil)
    {:ok, _} = Publication.publish(s.operator.id, s.org.id, custom.id, 2, "by-time", nil)
  end
end

Application.put_env(
  :ritmica,
  RitmicaWeb.Endpoint,
  Keyword.put(Application.fetch_env!(:ritmica, RitmicaWeb.Endpoint), :server, false)
)

{:ok, _} = Application.ensure_all_started(:ritmica)
BookingBuilderBenchmarkSeed.run()
