defmodule Ritmica.Reports.Nightly do
  @moduledoc "Schedules one Moscow-time cutoff for every organization and atomically publishes branch snapshots."
  use Oban.Worker,
    queue: :analytics,
    max_attempts: 5,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  import Ecto.Query
  alias Ritmica.{OrganizationStorage, Repo}
  alias Ritmica.Reports.DailyFacts
  alias Ritmica.LocalTime, as: Calendar
  alias Ritmica.Scheduling.ReportFacts

  @table "report_nightly_facts"
  @batch 100
  @snapshot_version 2

  # Cron and @reboot enqueue immediately. Include the day in Oban uniqueness
  # so a retry from yesterday cannot suppress today's dispatch.
  @impl true
  def new(args, opts) when map_size(args) == 0 do
    at = opts[:scheduled_at] || DateTime.utc_now()
    super(%{cutoff: DateTime.to_iso8601(cutoff(at))}, opts)
  end

  def new(args, opts), do: super(args, opts)

  def cutoff(now) do
    local = DateTime.shift_zone!(now, "Europe/Moscow")
    date = DateTime.to_date(local)
    day = if local.hour < 3, do: Date.add(date, -1), else: date
    DateTime.new!(day, ~T[03:00:00], "Europe/Moscow") |> DateTime.shift_zone!("Etc/UTC")
  end

  @impl true
  def perform(%Oban.Job{args: %{"org" => org, "branch" => id, "cutoff" => iso}}) do
    {:ok, at, _} = DateTime.from_iso8601(iso)

    Ritmica.Reports.Analytics.snapshot(fn ->
      OrganizationStorage.run(org, fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
          "report-nightly/#{org}/#{id}"
        ])

        case ReportFacts.nightly_branch(org, id) do
          nil ->
            {:ok, :ok}

          b ->
            Ritmica.Reports.Relations.rows([b], :nightly_locations, {:company, org}, :location)
            refresh(b, at)
        end
      end)
    end)
    |> Ritmica.OrganizationJobs.result()
  end

  def perform(%Oban.Job{args: %{"org" => org, "cutoff" => iso}}) do
    OrganizationStorage.run(org, fn ->
      ids =
        ReportFacts.nightly_ids(org)
        |> Ritmica.Reports.Relations.rows(:nightly_locations, {:company, org}, :location, & &1)

      insert_jobs(Enum.map(ids, &%{org: org, branch: &1, cutoff: iso}))
      {:ok, :ok}
    end)
    |> Ritmica.OrganizationJobs.result()
  end

  def perform(%Oban.Job{args: args, inserted_at: inserted}) do
    iso = args["cutoff"] || DateTime.to_iso8601(cutoff(inserted))
    cursor = args["after"] || 0

    orgs =
      Repo.all(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.organization_id > ^cursor,
          order_by: r.organization_id,
          limit: @batch,
          select: r.organization_id
        )
      )

    insert_jobs(Enum.map(orgs, &%{org: &1, cutoff: iso}))
    if length(orgs) == @batch, do: Oban.insert!(new(%{after: List.last(orgs), cutoff: iso}))
    :ok
  end

  defp insert_jobs(args), do: Enum.each(args, &Oban.insert!(new(&1)))

  def base(b),
    do: from(f in @table, where: f.organization_id == ^b.organization_id and f.branch_id == ^b.id)

  defp marker(b), do: Repo.one(from(f in base(b), where: f.kind == "ready", select: f.payload))

  def boundary(b), do: compatible(marker(b), b)

  defp compatible(marker, b) do
    case marker do
      %{"version" => @snapshot_version, "zone" => zone} = current when zone == b.time_zone ->
        current

      _ ->
        nil
    end
  end

  def ensure_queued(b, now) do
    Oban.insert!(
      new(%{org: b.organization_id, branch: b.id, cutoff: DateTime.to_iso8601(cutoff(now))})
    )

    :ok
  end

  def refresh(b, at) do
    current = marker(b)
    iso = DateTime.to_iso8601(at)

    if current &&
         (current["cutoff"] > iso or (current["cutoff"] == iso and compatible(current, b) != nil)) do
      {:ok, :ok}
    else
      first_live = Calendar.local_date(at, b)
      last = Date.add(first_live, -1)

      first = ReportFacts.first_day(b)

      Repo.delete_all(base(b))

      if Date.compare(first, last) != :gt do
        histories =
          Date.range(first, last)
          |> Enum.chunk_every(28)
          |> Enum.reduce(%{}, fn days, visits ->
            rows = DailyFacts.daily(b, Date.range(hd(days), List.last(days)), at)

            Repo.insert_all(
              @table,
              Enum.map(rows, fn {day, facts} -> entry(b, "daily", day, facts) end)
            )

            Enum.reduce(rows, visits, fn {day, facts}, acc ->
              Enum.reduce(facts["visits"], acc, fn id, clients ->
                Map.update(clients, id, [day], &[day | &1])
              end)
            end)
          end)

        save_contact_intervals(b, histories)
        save_rate_prefixes(b, last)
      end

      Repo.insert_all(@table, [
        entry(b, "ready", first_live, %{
          "version" => @snapshot_version,
          "zone" => b.time_zone,
          "cutoff" => DateTime.to_iso8601(at),
          "live_from" => Date.to_iso8601(first_live)
        })
      ])

      {:ok, :ok}
    end
  end

  # Store the interval in which the customer is overdue after each visit. A dated
  # report then needs one indexed branch scan without rebuilding the visit history.
  defp save_contact_intervals(b, histories) do
    histories
    |> Stream.flat_map(fn {client, dates} ->
      visits = Enum.reverse(dates)

      Enum.zip(visits, tl(visits) ++ [nil])
      |> Enum.map_reduce({nil, []}, fn {day, following}, {previous, gaps} ->
        gaps = if previous, do: Enum.sort([Date.diff(day, previous) | gaps]), else: []
        count = length(gaps)

        item =
          if count >= 2 do
            median = (Enum.at(gaps, div(count - 1, 2)) + Enum.at(gaps, div(count, 2))) / 2
            due = Date.add(day, trunc(median) + 1)

            if is_nil(following) or Date.before?(due, following) do
              entry(b, "contact/#{client}", day, %{
                "id" => client,
                "median" => median,
                "due" => Date.to_iso8601(due),
                "until" => following && Date.to_iso8601(following)
              })
            end
          end

        {item, {day, gaps}}
      end)
      |> elem(0)
      |> Enum.reject(&is_nil/1)
    end)
    |> Stream.chunk_every(1000)
    |> Enum.each(&Repo.insert_all(@table, &1))
  end

  def contact_rows(b, as_of, first_live, now) do
    day = Date.to_iso8601(as_of)

    returned =
      if Date.compare(as_of, first_live) == :lt,
        do: [],
        else:
          DailyFacts.visit_days(b, Date.range(first_live, as_of), now)
          |> Enum.flat_map(fn {_, f} -> f["visits"] end)

    returned = MapSet.new(returned)

    query =
      from(f in base(b),
        where:
          like(f.kind, "contact/%") and f.day <= ^as_of and
            fragment(
              "?->>'due' <= ? AND ( ?->>'until' IS NULL OR ?->>'until' > ?)",
              f.payload,
              type(^day, :string),
              f.payload,
              f.payload,
              type(^day, :string)
            ),
        select: {f.day, f.payload}
      )

    for {recent, p} <- Repo.all(query), not MapSet.member?(returned, p["id"]) do
      {at, _} = Calendar.bounds(recent, b)

      Ritmica.Reports.CardRows.row(p["id"], at, "contact", "customers", 1)
      |> Map.merge(%{
        branch_id: b.id,
        customer_id: p["id"],
        gap_days: Date.diff(as_of, recent),
        median_days: p["median"]
      })
    end
    |> Enum.sort_by(&{-(&1.gap_days - &1.median_days), &1.customer_id})
  end

  # Keep cumulative paid amounts and units, so a report can obtain historical
  # reference prices from one checkpoint plus at most one month of daily samples.
  defp save_rate_prefixes(b, last) do
    query =
      from(f in base(b),
        where: f.kind == "daily",
        order_by: f.day,
        select: {f.day, fragment("?->'paid'", f.payload)}
      )

    Repo.all(query)
    |> Enum.reduce(%{}, fn {day, paid}, prices ->
      weekday = Date.day_of_week(day)

      next =
        Enum.reduce(paid, prices, fn [hour, kind, currency, amount, units], acc ->
          Map.update(acc, {weekday, hour, kind, currency}, {amount, units}, fn {a, u} ->
            {a + amount, u + units}
          end)
        end)

      if day == last or day == Date.end_of_month(day) do
        items = for {{w, h, k, c}, {a, u}} <- next, do: [w, h, k, c, a, u]
        Repo.insert_all(@table, [entry(b, "rates", day, %{"items" => items})])
      end

      next
    end)
  end

  defp price_history(b, from_day, last, old) do
    prefix =
      Repo.one(
        from(f in base(b),
          where: f.kind == "rates" and f.day <= ^last,
          order_by: [desc: f.day],
          limit: 1,
          select: {f.day, f.payload}
        )
      )

    {items, samples} =
      case prefix do
        nil -> {[], old}
        {day, cache} -> {cache["items"], from(f in old, where: f.day > ^day)}
      end

    paid =
      Repo.all(from(f in samples, select: {f.day, %{"paid" => fragment("?->'paid'", f.payload)}}))

    empty =
      Repo.all(
        from(f in old,
          where: f.day >= ^from_day,
          select: {f.day, %{"empty" => fragment("?->'empty'", f.payload)}}
        )
      )

    [{last, %{"rates" => items}} | paid ++ empty]
  end

  defp entry(b, kind, day, payload),
    do: %{
      organization_id: b.organization_id,
      branch_id: b.id,
      kind: kind,
      day: day,
      payload: payload
    }

  def data(b, from_day, last, now, marker, number) do
    first_live = Date.from_iso8601!(marker["live_from"])
    old = from(f in base(b), where: f.kind == "daily" and f.day <= ^last, order_by: f.day)

    historical =
      if number == 30 do
        Repo.all(from(f in old, select: {f.day, %{visits: fragment("?->'visits'", f.payload)}}))
      else
        price_history(b, from_day, last, old)
      end

    today = Calendar.local_date(now, b)
    finish = Enum.min([today, last], Date)
    # Insist on a background catch-up if the previous snapshot is several days old.
    if Date.diff(finish, first_live) > 2 do
      ensure_queued(b, now)
      {:updating, historical}
    else
      live =
        if Date.compare(first_live, finish) != :gt do
          range = Date.range(first_live, finish)

          if number == 30,
            do: DailyFacts.visit_days(b, range, now),
            else: DailyFacts.daily(b, range, now)
        else
          []
        end

      {:ready,
       Enum.map(historical ++ live, fn {day, facts} ->
         if number == 63 and Date.before?(day, from_day),
           do: {day, Map.take(facts, ["paid"])},
           else: {day, facts}
       end)}
    end
  end
end
