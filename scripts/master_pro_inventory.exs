# mix run --no-start scripts/master_pro_inventory.exs <UTC instant> <output.json>
alias Ritmica.{OrganizationStorage, Repo}
alias Ritmica.Scheduling.BookingWeek

[stamp, output] = System.argv()
{:ok, now, 0} = DateTime.from_iso8601(stamp)
Application.ensure_all_started(:ecto_sql)
Application.ensure_all_started(:postgrex)
Application.ensure_all_started(:tzdata)
{:ok, _} = Repo.start_link()

# Roll back any availability projection refreshed during the sample.
{:error, {:snapshot, report}} =
  Repo.transaction(
    fn ->
      Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")

      routes =
        Repo.query!(
          "SELECT organization_id, source, schema_version FROM platform.organization_routes ORDER BY 1"
        ).rows

      report =
        for [org, source, version] <- routes do
          schema =
            if source == "legacy", do: "public", else: OrganizationStorage.studio_prefix(org)

          rows = fn sql -> Repo.query!(String.replace(sql, "@.", schema <> "."), [org]).rows end

          counts =
            Map.new(
              ~w(branches service_categories services bookings booking_reservations visit_passes),
              fn table ->
                [[count]] = rows.("SELECT count(*) FROM @.#{table} WHERE organization_id=$1")
                {table, count}
              end
            )

          windows_installed =
            Repo.query!("SELECT to_regclass($1) IS NOT NULL", [schema <> ".journal_windows"]).rows ==
              [[true]]

          windows =
            if windows_installed do
              rows.(
                "SELECT id,branch_id,performer_id,kind,starts_at,ends_at,session_start,service_ids FROM @.journal_windows WHERE organization_id=$1 ORDER BY id"
              )
            else
              []
            end

          breakdown =
            for {table, column} <- [
                  {"services", "service_type"},
                  {"schedule_rules", "kind"},
                  {"service_branches", "visible"},
                  {"branch_category_settings", "visible"}
                ],
                into: %{} do
              {table,
               rows.(
                 "SELECT #{column}, count(*) FROM @.#{table} WHERE organization_id=$1 GROUP BY 1 ORDER BY 1"
               )}
            end

          samples =
            for [branch, zone] <-
                  rows.(
                    "SELECT id,time_zone FROM @.branches WHERE organization_id=$1 ORDER BY id"
                  ),
                offset <- [0, 1, 3] do
              day = now |> DateTime.shift_zone!(zone) |> DateTime.to_date() |> Date.add(offset)

              result =
                OrganizationStorage.run(org, fn ->
                  BookingWeek.read(org, branch, nil, :any, day, day, nil, now)
                end)

              times =
                case result do
                  {:ok, %{times: times}} -> times
                  {:error, :invalid_selection} -> "outside_horizon"
                end

              %{branch: branch, day: day, times: times}
            end

          %{
            org: org,
            source: source,
            version: version,
            counts: counts,
            breakdown: breakdown,
            samples: samples,
            windows: windows,
            reservations:
              rows.(
                "SELECT id, starts_at, ends_at, service_id, parent_booking_id, converted_booking_id FROM @.booking_reservations WHERE organization_id=$1 ORDER BY id"
              ),
            passes:
              rows.(
                "SELECT id,total,available,service_id FROM @.visit_passes WHERE organization_id=$1 ORDER BY id"
              ),
            categories:
              rows.(
                "SELECT c.id,array_remove(array_agg(DISTINCT s.service_type ORDER BY s.service_type),NULL) FROM @.service_categories c LEFT JOIN @.services s ON s.category_id=c.id AND s.organization_id=c.organization_id WHERE c.organization_id=$1 GROUP BY c.id ORDER BY c.id"
              ),
            uncategorized:
              rows.(
                "SELECT id FROM @.services WHERE organization_id=$1 AND category_id IS NULL ORDER BY id"
              ),
            members:
              rows.(
                "SELECT role,count(*) FROM public.memberships WHERE organization_id=$1 GROUP BY 1 ORDER BY 1"
              ),
            online_hours:
              rows.(
                "SELECT count(*) FROM @.online_booking_hours h JOIN @.branches b ON b.id=h.branch_id WHERE b.organization_id=$1"
              ),
            sessions:
              Repo.query!(
                "SELECT id,starts_at,service_id,capacity FROM #{schema}.class_sessions WHERE organization_id=$1 AND starts_at >= $2 AND cancelled_at IS NULL ORDER BY id",
                [org, DateTime.to_naive(now)]
              ).rows,
            publications:
              rows.(
                "SELECT id, version_id FROM @.publications WHERE organization_id=$1 AND archived_at IS NULL AND version_id IS NOT NULL ORDER BY id"
              ),
            addresses:
              rows.(
                "SELECT id,md5(host) FROM public.site_addresses WHERE organization_id=$1 ORDER BY id"
              ),
            bookings:
              rows.(
                "SELECT id,service_id,status,starts_at,ends_at,price_minor FROM @.bookings WHERE organization_id=$1 ORDER BY id"
              ),
            payments:
              rows.(
                "SELECT id,status,amount_minor FROM @.payment_attempts WHERE organization_id=$1 ORDER BY id"
              ),
            refunds:
              rows.(
                "SELECT id,status,amount_minor FROM @.payment_refunds WHERE organization_id=$1 ORDER BY id"
              )
          }
        end

      Repo.rollback({:snapshot, report})
    end,
    timeout: :infinity
  )

File.write!(output, Jason.encode!(report, pretty: true))
