# In-process endpoint profile. Regenerates stale daily projections on an isolated database.
defmodule BookingBuilderProfile do
  import Ecto.Query, only: [from: 2]
  alias Ritmica.Repo

  def run(path, samples, mode) do
    [studio | _] = path |> File.read!() |> Jason.decode!()
    branch = hd(studio["branches"])
    date = branch["today"]
    org = studio["org"]
    suffix = "branch_id=#{branch["id"]}&service_id=#{studio["service"]}&date=#{date}"
    classic = "/public/#{studio["slug"]}/f/classic"
    legacy = "/public/#{studio["slug"]}/form/availability"

    :ok =
      :telemetry.attach_many(
        "booking-builder-profile",
        [
          [:ritmica, :repo, :query],
          [:ritmica, :scheduling, :projection],
          [:ritmica, :publication, :cache]
        ],
        &__MODULE__.observe/4,
        nil
      )

    case mode do
      ["routes"] ->
        profile_cold_routes(classic, suffix, org, samples)

      ["time-first"] ->
        url =
          "/public/#{studio["slug"]}/f/by-time/availability?view=week&branch_id=#{branch["id"]}&date=#{date}"

        profile_time_first(url, org, samples)

      _ ->
        profile_week(classic, legacy, branch, studio, suffix, samples, mode != ["week"])
    end
  end

  defp profile_time_first(url, org, samples) do
    cold =
      for _ <- 1..samples do
        clear(org)

        Repo.query!(
          "UPDATE public_catalog_revisions SET revision = nextval('public_catalog_revision_seq') WHERE organization_id = $1",
          [org]
        )

        sample(fn -> request(url) end)
      end

    prewarm_days(org)
    warm = for _ <- 1..samples, do: sample(fn -> request(url) end)
    IO.puts(Jason.encode!(%{cold_week: stats(cold), warm_week: stats(warm)}, pretty: true))

    Process.put(:capture_plans, true)
    clear(org)
    sample(fn -> request(url) end)
    explain_plans()
  end

  defp prewarm_days(org) do
    date = Date.utc_today()
    first = Date.add(date, -2)
    last = Date.add(date, 9)

    rows =
      Repo.all(
        from(d in Ritmica.Scheduling.Projection,
          where: d.organization_id == ^org and d.day >= ^first and d.day <= ^last
        )
      )

    for projection <- rows do
      Ritmica.Scheduling.Projection.perform(%Oban.Job{
        args: %{
          "version" => 1,
          "organization_id" => projection.organization_id,
          "id" => projection.id,
          "revision" => projection.revision
        }
      })
    end
  end

  defp profile_cold_routes(path, filters, org, samples) do
    week = endpoint(path <> "/availability?view=week&" <> filters, "application/json")
    [%{"starts_at" => time} | _] = Jason.decode!(week.resp_body)["data"]["times"]

    exact =
      path <>
        "/availability?view=time&" <> filters <> "&" <> URI.encode_query(%{"starts_at" => time})

    cold_time =
      for _ <- 1..samples do
        clear(org)
        sample(fn -> request(exact) end)
      end

    cold_html =
      for _ <- 1..samples do
        :sys.replace_state(Ritmica.Publication.PublicCache, fn _ ->
          :ets.delete_all_objects(Ritmica.Publication.PublicCache)
          0
        end)

        sample(fn -> byte_size(endpoint(path, "text/html").resp_body) end)
      end

    IO.puts(
      Jason.encode!(%{cold_time: stats(cold_time), cold_html: stats(cold_html)}, pretty: true)
    )
  end

  defp profile_week(classic, legacy, branch, studio, suffix, samples, comparison) do
    org = studio["org"]
    date = branch["today"]
    clear(org)

    cold =
      for _ <- 1..samples do
        clear(org)
        sample(fn -> request(classic <> "/availability?view=week&" <> suffix) end)
      end

    warm =
      for _ <- 1..samples do
        sample(fn -> request(classic <> "/availability?view=week&" <> suffix) end)
      end

    baseline =
      for _ <- 1..samples, comparison do
        sample(fn ->
          for offset <- 0..6 do
            date = Date.from_iso8601!(date) |> Date.add(offset)

            request(
              legacy <> "?branch_id=#{branch["id"]}&service_id=#{studio["service"]}&date=#{date}"
            )
          end
          |> Enum.sum()
        end)
      end

    catalog = classic <> "/catalog?format=compact"

    cold_catalog =
      for _ <- 1..samples do
        Repo.query!(
          "UPDATE public_catalog_revisions SET revision = nextval('public_catalog_revision_seq') WHERE organization_id = $1",
          [org]
        )

        sample(fn -> request(catalog) end)
      end

    warm_catalog = for _ <- 1..samples, do: sample(fn -> request(catalog) end)

    report = %{
      cold_week: stats(cold),
      warm_week: stats(warm),
      cold_catalog: stats(cold_catalog),
      warm_catalog: stats(warm_catalog)
    }

    report = if comparison, do: Map.put(report, :legacy_seven_days, stats(baseline)), else: report
    IO.puts(Jason.encode!(report, pretty: true))

    Process.put(:capture_plans, true)
    clear(org)
    sample(fn -> request(classic <> "/availability?view=week&" <> suffix) end)
    sample(fn -> request(classic <> "/catalog?format=compact") end)

    explain_plans()
  end

  defp explain_plans do
    for {sql, params} <- Process.get(:plans, []) |> Enum.uniq_by(&elem(&1, 0)) do
      case Repo.query("EXPLAIN (ANALYZE, BUFFERS) " <> sql, params) do
        {:ok, result} -> IO.puts(:stderr, Enum.map_join(result.rows, "\n", &hd/1) <> "\n")
        {:error, error} -> IO.puts(:stderr, Exception.message(error))
      end
    end
  end

  def observe([:ritmica, :repo, :query], measurements, metadata, _) do
    if Process.get(:collect) do
      count(:sql, 1)
      count(:query_time, measurements[:query_time] || 0)
      count(:queue_time, measurements[:queue_time] || 0)

      if Process.get(:capture_plans) == true and
           metadata.source in ["availability_days", "performer_occupancies", "offerings"] and
           String.starts_with?(metadata.query, "SELECT") do
        Process.put(:plans, [{metadata.query, metadata.params} | Process.get(:plans, [])])
      end
    end
  end

  def observe([:ritmica, :scheduling, :projection], measurements, _, _) do
    if Process.get(:collect) do
      count(:projection_hits, measurements.hits)
      count(:projection_misses, measurements.misses)
    end
  end

  def observe([:ritmica, :publication, :cache], _, metadata, _) do
    if Process.get(:collect), do: count(metadata.outcome, 1)
  end

  defp count(key, value),
    do: Process.put(:counts, Map.update(Process.get(:counts), key, value, &(&1 + value)))

  defp clear(org) do
    Repo.query!(
      "UPDATE availability_days SET projected_revision = NULL WHERE organization_id = $1 AND projected_revision IS NOT NULL",
      [org]
    )
  end

  defp request(path), do: byte_size(endpoint(path, "application/json").resp_body)

  defp endpoint(path, accept) do
    conn =
      Plug.Test.conn(:get, "http://127.0.0.1" <> path)
      |> Plug.Conn.put_req_header("accept", accept)
      |> RitmicaWeb.Endpoint.call(RitmicaWeb.Endpoint.init([]))

    200 = conn.status
    conn
  end

  defp sample(fun) do
    Process.put(:counts, %{})
    Process.put(:collect, true)
    {micros, size} = :timer.tc(fun)
    Process.put(:collect, false)
    Map.merge(Process.get(:counts), %{duration: micros, bytes: size})
  end

  defp stats(samples) do
    fields = [
      :duration,
      :sql,
      :query_time,
      :queue_time,
      :projection_hits,
      :projection_misses,
      :hit,
      :miss,
      :bytes
    ]

    Map.new(fields, fn field ->
      values = Enum.map(samples, &Map.get(&1, field, 0)) |> Enum.sort()
      total = length(values)

      stat =
        Map.new([50, 95, 99], fn percentile ->
          value = Enum.at(values, ceil(total * percentile / 100) - 1)

          value =
            case field do
              :duration ->
                value / 1000

              time when time in [:query_time, :queue_time] ->
                System.convert_time_unit(value, :native, :microsecond) / 1000

              _ ->
                value
            end

          {"p#{percentile}", value}
        end)

      {field, stat}
    end)
    |> Map.put(:samples, length(samples))
  end
end

Application.put_env(
  :ritmica,
  RitmicaWeb.Endpoint,
  Keyword.put(Application.fetch_env!(:ritmica, RitmicaWeb.Endpoint), :server, false)
)

Application.put_env(
  :ritmica,
  Oban,
  Keyword.put(Application.fetch_env!(:ritmica, Oban), :testing, :manual)
)

{:ok, _} = Application.ensure_all_started(:ritmica)
Logger.configure(level: :warning)
[path, samples | mode] = System.argv()
BookingBuilderProfile.run(path, String.to_integer(samples), mode)
