defmodule Ritmica.ReportCardsTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Bookings, Identity, Organizations, Payments}
  alias Ritmica.Reports.{Boards, CardQuery, Catalog, Exports}

  test "report catalog keeps stable numbers and searches titles and business questions" do
    assert Enum.map(Catalog.search(), & &1.number) == Enum.to_list(1..63) -- [6, 53]
    assert [%{number: 4}] = Catalog.search("04 кассе")
    assert [] = Catalog.search("фоне клубов")
    assert Catalog.get(53) == nil
    assert [%{number: 13}] = Catalog.search("заполнены групповые")
  end

  test "cash in May, June refund, drill-down and Excel use the same journal rows" do
    s = studio("card-report")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll, :payments])

    admin = account("Reports admin")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    p = performer(s)
    shift(s, p)

    {:ok, [booking]} =
      Bookings.book(s.owner.id, s.org.id, "visit", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), p)
      ])

    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "cash", [booking], :cash)
    {:ok, [_]} = Bookings.cancel(s.owner.id, s.org.id, "cancel", booking, "studio")
    [payment, refund] = Enum.sort_by(Repo.all(Ritmica.Payments.CashEntry), & &1.id)
    Repo.update!(Ecto.Changeset.change(payment, inserted_at: ~U[2026-05-31 10:00:00.000000Z]))
    Repo.update!(Ecto.Changeset.change(refund, inserted_at: ~U[2026-06-01 10:00:00.000000Z]))

    for {day, kind} <- [{~D[2026-05-31], "charge"}, {~D[2026-06-01], "refund"}] do
      assert {:ok, %{totals: [%{series: ^kind, value: 150_000}], rows: [%{value: 150_000}]}} =
               CardQuery.read(admin.id, s.org.id, 4, day, day)
    end

    first = ~D[2026-05-01]
    last = ~D[2026-06-30]

    assert {:error, :not_found} =
             CardQuery.read(admin.id, s.org.id, 4, first, last, %{
               "branch_ids" => [add_branch(s).id]
             })

    assert {:ok, id} = Exports.queue(admin.id, s.org.id, 4, first, last)
    assert {:error, :pending} = Exports.download(admin.id, s.org.id, id)
    assert :ok = Exports.process(s.org.id, id, "generate")
    assert {:ok, %{bytes: bytes}} = Exports.download(admin.id, s.org.id, id)
    {:ok, book} = XlsxReader.open(bytes, source: :binary)
    {:ok, rows} = XlsxReader.sheet(book, "Ritmica")

    for kind <- ["charge", "refund"], label <- ["Итого", "Детализация"] do
      assert Enum.any?(rows, &(Enum.take(&1, 4) == [label, kind, "RUB", 150_000]))
    end

    assert {:ok, second} = Exports.queue(admin.id, s.org.id, 4, first, last)
    {:ok, _} = Identity.revoke_member(s.owner.id, s.org.id, admin.id)
    assert {:error, :forbidden} = Exports.download(admin.id, s.org.id, id)
    assert :ok = Exports.process(s.org.id, second, "generate")
    assert %{status: :failed, content: nil} = Repo.get!(Exports, second)
    assert {:ok, empty} = Exports.queue(s.owner.id, s.org.id, 3, first, last)
    assert :ok = Exports.process(s.org.id, empty, "generate")
    assert {:ok, %{bytes: empty_data}} = Exports.download(s.owner.id, s.org.id, empty)
    {:ok, book} = XlsxReader.open(empty_data, source: :binary)
    {:ok, empty_rows} = XlsxReader.sheet(book, "Ritmica")
    assert ["Состояние", "no_history"] in empty_rows
    file = Repo.get!(Exports, empty)
    Repo.update!(Ecto.Changeset.change(file, expires_at: DateTime.add(DateTime.utc_now(), -1)))
    assert {:error, :expired} = Exports.download(s.owner.id, s.org.id, empty)
    assert :ok = Exports.process(s.org.id, empty, "expire")
    refute Repo.get(Exports, empty)
  end

  test "a generation failure leaves no file and marks the export failed on the last attempt" do
    s = studio("export-terminal-failure")
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    assert {:ok, id} = Exports.queue(s.owner.id, s.org.id, 3, s.day, s.day)

    assert [job] = all_enqueued(worker: Exports.Worker, args: %{id: id, action: "generate"})

    Repo.query!("""
    CREATE FUNCTION test_export_write_failure() RETURNS trigger LANGUAGE plpgsql AS
    $$ BEGIN RAISE EXCEPTION 'fixture export write failed' USING ERRCODE = '55P03'; END; $$
    """)

    Repo.query!("""
    CREATE TRIGGER test_export_write_failure BEFORE UPDATE ON report_exports
    FOR EACH ROW WHEN (NEW.status = 'ready') EXECUTE FUNCTION test_export_write_failure()
    """)

    assert_raise Postgrex.Error, ~r/fixture export write failed/, fn ->
      Exports.Worker.perform(%{job | attempt: job.max_attempts - 1})
    end

    assert %{status: :pending, content: nil} = Repo.get!(Exports, id)
    assert :ok = Exports.Worker.perform(%{job | attempt: job.max_attempts})
    assert %{status: :failed, content: nil} = Repo.get!(Exports, id)

    assert {:error, {:export_failed, "calculation_failed"}} =
             Exports.download(s.owner.id, s.org.id, id)
  end

  test "a mature small cohort keeps its counts and a young cohort awaits the observation window" do
    s = studio("cohort")
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    p = performer(s)
    shift(s, p)

    {:ok, ids} =
      Bookings.book(
        s.owner.id,
        s.org.id,
        "cohort",
        s.customer.id,
        Enum.map([~T[10:00:00], ~T[12:00:00]], &selection(s, moment(s, &1), p))
      )

    {:ok, second} =
      Ritmica.Customers.create(s.owner.id, s.org.id, s.branch.id, %{
        name: "Second",
        phone: "+79991234568"
      })

    {:ok, [other_id]} =
      Bookings.book(s.owner.id, s.org.id, "second-cohort-client", second.id, [
        selection(s, moment(s, ~T[14:00:00]), p)
      ])

    day = Date.add(Date.utc_today(), -120)

    for {id, at, time} <-
          Enum.zip([
            ids ++ [other_id],
            [day, Date.add(day, 5), day],
            [~T[12:00:00], ~T[12:00:00], ~T[14:00:00]]
          ]) do
      booking = Repo.get!(Ritmica.Scheduling.Booking, id)
      start = moment(s, time, at)

      Repo.update!(
        Ecto.Changeset.change(booking,
          attendance: :arrived,
          starts_at: start,
          ends_at: DateTime.add(start, 60, :minute)
        )
      )
    end

    assert {:ok,
            %{
              state: :small_sample,
              totals: [%{value: 1, denominator: 2, comparison_note: "Мало данных для сравнения"}]
            }} = CardQuery.read(s.owner.id, s.org.id, 16, day, day)

    {:ok, id} = Exports.queue(s.owner.id, s.org.id, 16, day, day)
    assert :ok = Exports.process(s.org.id, id, "generate")
    {:ok, %{bytes: bytes}} = Exports.download(s.owner.id, s.org.id, id)
    {:ok, book} = XlsxReader.open(bytes, source: :binary)
    {:ok, rows} = XlsxReader.sheet(book, "Ritmica")

    assert Enum.any?(rows, fn row ->
             Enum.take(row, 5) == ["Итого", "returned_90d", "customers", 1, 2] and
               "Мало данных для сравнения" in row
           end)

    assert {:ok, %{totals: [%{value: 2, unit: "visits"}]}} =
             CardQuery.read(s.owner.id, s.org.id, 3, day, day)

    assert {:ok, %{state: :no_history}} =
             CardQuery.read(s.owner.id, s.org.id, 3, day, day, %{
               "service_ids" => [99_999_999]
             })

    assert {:ok, %{state: :source_disabled, totals: []}} =
             CardQuery.read(s.owner.id, s.org.id, 21, day, day)

    assert {:error, :unknown_report} = CardQuery.read(s.owner.id, s.org.id, 6, day, day)
  end

  test "root retries keep the scheduled Moscow day including legacy jobs" do
    alias Ritmica.Reports.Nightly
    s = studio("pinned-night")
    before = ~U[2026-06-01 23:59:59Z]
    after_at = ~U[2026-06-02 00:00:00Z]
    job = Nightly.new(%{}, scheduled_at: before) |> Ecto.Changeset.apply_changes()
    assert Jason.decode!(Jason.encode!(job.args)) == %{"cutoff" => "2026-06-01T00:00:00Z"}
    assert Nightly.new(%{}, scheduled_at: after_at).changes.args != job.args

    assert :ok =
             Nightly.perform(%Oban.Job{
               args: %{},
               inserted_at: before,
               scheduled_at: after_at,
               attempt: 2
             })

    assert_enqueued(worker: Nightly, args: %{org: s.org.id, cutoff: "2026-06-01T00:00:00Z"})
  end

  test "three missed nights recover all local days and an old retry cannot replace the snapshot" do
    alias Ritmica.Reports.{Nightly, DailyFacts}
    import Ecto.Query
    s = studio("recover-night")
    at = Nightly.cutoff(DateTime.utc_now())
    old = DateTime.add(at, -4, :day)

    for branch <- [s.branch, add_branch(s)] do
      zone = if branch.id == s.branch.id, do: "Europe/Moscow", else: "America/New_York"

      b =
        Repo.update!(
          Ecto.Changeset.change(branch,
            time_zone: zone,
            inserted_at:
              DateTime.truncate(DateTime.add(old, -2, :day), :second)
              |> Map.put(:microsecond, {0, 6})
          )
        )

      run = fn t ->
        Nightly.perform(%Oban.Job{
          args: %{"org" => s.org.id, "branch" => b.id, "cutoff" => DateTime.to_iso8601(t)}
        })
      end

      assert :ok = run.(old)
      live = Ritmica.LocalTime.local_date(at, b)
      assert {:updating, _} = Nightly.data(b, live, live, at, Nightly.boundary(b), 63)
      assert :ok = run.(at)
      assert :ok = run.(old)
      marker = Nightly.boundary(b)
      assert marker["cutoff"] == DateTime.to_iso8601(at)
      assert marker["live_from"] == Date.to_iso8601(live)
      assert is_nil(Nightly.boundary(%{b | time_zone: "Etc/UTC"}))
      range = Date.range(Ritmica.LocalTime.local_date(b.inserted_at, b), Date.add(live, -1))

      rows =
        Repo.all(
          from(f in Nightly.base(b),
            where: f.kind == "daily",
            order_by: f.day,
            select: {f.day, f.payload}
          )
        )

      assert rows == DailyFacts.daily(Map.put(b, :schedule_mode, :pro), range, at)
      ready = from(f in Nightly.base(b), where: f.kind == "ready")
      Repo.update_all(ready, set: [payload: Map.put(marker, "version", 0)])
      assert Nightly.boundary(b) == nil
      assert :ok = run.(at)
      assert Nightly.boundary(b) == marker
    end
  end

  test "nightly cutoff is shared, a visit at the boundary is counted once and replay is idempotent" do
    alias Ritmica.Reports.Nightly
    assert Nightly.cutoff(~U[2026-06-01 23:59:59Z]) == ~U[2026-06-01 00:00:00Z]
    assert Nightly.cutoff(~U[2026-06-02 00:00:00Z]) == ~U[2026-06-02 00:00:00Z]
    s = studio("nightly-report")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll, :payments])

    p = performer(s)
    shift(s, p)

    {:ok, ids} =
      Bookings.book(
        s.owner.id,
        s.org.id,
        "night-visits",
        s.customer.id,
        Enum.map(
          [~T[10:00:00], ~T[12:00:00], ~T[14:00:00], ~T[16:00:00]],
          &selection(s, moment(s, &1), p)
        )
      )

    now = DateTime.utc_now()
    at = Nightly.cutoff(now)
    day = Ritmica.Scheduling.Calendar.local_date(at, s.branch)

    for {id, days_ago} <- Enum.zip(ids, [23, 17, 9, 0]) do
      time =
        if days_ago == 0,
          do: %{at | microsecond: {0, 6}},
          else: moment(s, ~T[12:00:00], Date.add(day, -days_ago))

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Ritmica.Scheduling.Booking, id),
          starts_at: time,
          ends_at: DateTime.add(time, 30, :minute),
          attendance: :arrived
        )
      )
    end

    job = %Oban.Job{
      args: %{"org" => s.org.id, "branch" => s.branch.id, "cutoff" => DateTime.to_iso8601(at)}
    }

    assert {:ok, %{state: :updating}} = CardQuery.read(s.owner.id, s.org.id, 30, day, day)
    assert :ok = Nightly.perform(job)
    assert :ok = Nightly.perform(job)
    yesterday = Date.add(day, -1)

    assert {:ok, %{rows: [%{gap_days: 8, median_days: 7.0}]}} =
             CardQuery.read(s.owner.id, s.org.id, 30, yesterday, yesterday)

    assert {:ok, %{rows: []}} = CardQuery.read(s.owner.id, s.org.id, 30, day, day)
    assert {:ok, %{estimate: true}} = CardQuery.read(s.owner.id, s.org.id, 63, yesterday, day)

    # Dropping the middle visit leaves fewer than three. Two on the same
    # day restore three visits and a zero gap in the median.
    middle = Repo.get!(Ritmica.Scheduling.Booking, Enum.at(ids, 1))
    Repo.update!(Ecto.Changeset.change(middle, attendance: :waiting))

    next = fn n ->
      Nightly.perform(%{
        job
        | args: Map.put(job.args, "cutoff", DateTime.to_iso8601(DateTime.add(at, n, :day)))
      })
    end

    assert :ok = next.(1)
    assert {:ok, %{rows: []}} = CardQuery.read(s.owner.id, s.org.id, 30, yesterday, yesterday)
    t = moment(s, ~T[14:00:00], Date.add(day, -9))

    Repo.update!(
      Ecto.Changeset.change(Repo.get!(Ritmica.Scheduling.Booking, middle.id),
        attendance: :arrived,
        starts_at: t,
        ends_at: DateTime.add(t, 30, :minute)
      )
    )

    assert :ok = next.(2)

    assert {:ok, %{rows: [%{gap_days: 8, median_days: 7.0}]}} =
             CardQuery.read(s.owner.id, s.org.id, 30, yesterday, yesterday)

    assert {:ok, %{rows: []}} =
             CardQuery.read(s.owner.id, s.org.id, 30, Date.add(day, -2), Date.add(day, -2))
  end

  test "empty-hour estimate uses the paid hourly rate in the selected branch" do
    alias Ritmica.Reports.Nightly
    s = studio("empty-hour-rate")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :reports_and_payroll])

    p = performer(s)
    shift(s, p)

    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, "paid-hour", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), p)
      ])

    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "cash-hour", [id], :cash)
    day = Date.add(s.day, -21)
    later = Date.add(day, 7)
    time = moment(s, ~T[10:00:00], day)

    Repo.update!(
      Ecto.Changeset.change(Repo.get!(Ritmica.Scheduling.Booking, id),
        starts_at: time,
        ends_at: DateTime.add(time, 30, :minute),
        attendance: :arrived
      )
    )

    at = Nightly.cutoff(DateTime.utc_now())

    assert :ok =
             Nightly.perform(%Oban.Job{
               args: %{
                 "org" => s.org.id,
                 "branch" => s.branch.id,
                 "cutoff" => DateTime.to_iso8601(at)
               }
             })

    assert {:ok,
            %{
              estimate: true,
              totals: [%{series: "estimated_personal", unit: "RUB", value: 300_000}]
            }} = CardQuery.read(s.owner.id, s.org.id, 63, later, later, %{"hours" => [10]})

    assert {:ok, %{state: :no_paid_analogues, totals: []}} =
             CardQuery.read(s.owner.id, s.org.id, 63, later, later, %{"hours" => [11]})

    assert {:ok, file} = Exports.queue(s.owner.id, s.org.id, 63, later, later, %{"hours" => [10]})
    assert :ok = Exports.process(s.org.id, file, "generate")
    assert {:ok, %{bytes: bytes}} = Exports.download(s.owner.id, s.org.id, file)
    {:ok, book} = XlsxReader.open(bytes, source: :binary)
    {:ok, rows} = XlsxReader.sheet(book, "Ritmica")
    assert Enum.any?(rows, &(Enum.take(&1, 4) == ["Итого", "estimated_personal", "RUB", 300_000]))

    assert [
             "Граница ночного расчёта по локациям",
             Jason.encode!(%{s.branch.id => DateTime.to_iso8601(at)})
           ] in rows

    {:ok, _} = Bookings.cancel(s.owner.id, s.org.id, "return-hour", id, "studio")

    assert :ok =
             Nightly.perform(%Oban.Job{
               args: %{
                 "org" => s.org.id,
                 "branch" => s.branch.id,
                 "cutoff" => DateTime.to_iso8601(DateTime.add(at, 1, :day))
               }
             })

    assert {:ok, %{state: :no_paid_analogues, totals: []}} =
             CardQuery.read(s.owner.id, s.org.id, 63, later, later, %{"hours" => [10]})
  end

  test "group estimates use vacant seats and a paid seat for the same service" do
    alias Ritmica.Reports.Nightly
    s = studio("empty-group-seats")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :reports_and_payroll])

    p = performer(s)
    shift(s, p)

    %{sessions: [first, second]} =
      series(s, p, [moment(s, ~T[10:00:00]), moment(s, ~T[12:00:00])], 3)

    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, "group", s.customer.id, [
        %{branch_id: s.branch.id, session_id: first.id}
      ])

    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "paid-seat", [id], :cash)
    day = Date.add(s.day, -21)
    later = Date.add(day, 7)

    for {session, d} <- [{first, day}, {second, later}] do
      time = moment(s, ~T[10:00:00], d)
      attrs = [starts_at: time, ends_at: DateTime.add(time, 30, :minute)]
      Repo.update!(Ecto.Changeset.change(session, attrs))

      if session.id == first.id do
        Repo.update!(
          Ecto.Changeset.change(
            Repo.get!(Ritmica.Scheduling.Booking, id),
            [attendance: :arrived] ++ attrs
          )
        )
      end
    end

    at = Nightly.cutoff(DateTime.utc_now())

    assert :ok =
             Nightly.perform(%Oban.Job{
               args: %{
                 "org" => s.org.id,
                 "branch" => s.branch.id,
                 "cutoff" => DateTime.to_iso8601(at)
               }
             })

    assert {:ok, %{totals: totals}} =
             CardQuery.read(s.owner.id, s.org.id, 63, later, later, %{"hours" => [10]})

    assert Enum.any?(
             totals,
             &(&1.series == "estimated_group_#{s.service.id}" and &1.value == 450_000)
           )
  end

  test "group cancellations, new bookings and occupancy remain independent in the report and Excel" do
    s = studio("group-movements")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :reports_and_payroll])

    p = performer(s)
    shift(s, p)
    %{sessions: [session]} = series(s, p, [moment(s, ~T[10:00:00])], 10)

    book = fn index ->
      {:ok, customer} =
        Ritmica.Customers.create(s.owner.id, s.org.id, s.branch.id, %{
          name: "Client #{index}",
          phone: "+7999765432#{index}"
        })

      {:ok, [id]} =
        Bookings.book(s.owner.id, s.org.id, "group-#{index}", customer.id, [
          %{branch_id: s.branch.id, session_id: session.id}
        ])

      id
    end

    [first | _] = Enum.map(1..7, book)
    {:ok, [_]} = Bookings.cancel(s.owner.id, s.org.id, "cancel", first, "studio")
    assert {:ok, %{totals: earlier}} = CardQuery.read(s.owner.id, s.org.id, 15, s.day, s.day)
    assert Enum.any?(earlier, &(&1.series == "group_new_after_cancellation" and &1.value == 0))
    book.(8)
    {:ok, %{totals: totals}} = CardQuery.read(s.owner.id, s.org.id, 15, s.day, s.day)

    expected = [
      {"group_cancelled", "bookings", 1, nil},
      {"group_new_after_cancellation", "bookings", 1, nil},
      {"group_occupied", "seats", 7, 10}
    ]

    {:ok, id} = Exports.queue(s.owner.id, s.org.id, 15, s.day, s.day)
    assert :ok = Exports.process(s.org.id, id, "generate")
    {:ok, %{bytes: bytes}} = Exports.download(s.owner.id, s.org.id, id)
    {:ok, book} = XlsxReader.open(bytes, source: :binary)
    {:ok, rows} = XlsxReader.sheet(book, "Ritmica")

    for {series, unit, value, denom} <- expected do
      assert Enum.any?(
               totals,
               &(&1.series == series and &1.unit == unit and &1.value == value and
                   &1.denominator == denom)
             )

      assert Enum.any?(rows, fn row ->
               Enum.take(row, 4) == ["Итого", series, unit, value] and Enum.at(row, 4) == denom
             end)
    end

    refute Enum.any?(totals, &(&1.series == "estimated_loss"))
  end

  test "a rebooked personal slot removes the estimated loss from an earlier cancellation" do
    s = studio("rebooked-report")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :reports_and_payroll])

    p = performer(s)
    shift(s, p)
    request = [selection(s, moment(s, ~T[10:00:00]), p)]
    {:ok, [original]} = Bookings.book(s.owner.id, s.org.id, "first", s.customer.id, request)
    {:ok, [_]} = Bookings.cancel(s.owner.id, s.org.id, "cancel", original, "studio")
    assert {:ok, %{totals: totals}} = CardQuery.read(s.owner.id, s.org.id, 15, s.day, s.day)
    assert Enum.any?(totals, &(&1.series == "estimated_loss" and &1.value == 150_000))
    {:ok, [replacement]} = Bookings.book(s.owner.id, s.org.id, "second", s.customer.id, request)
    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "paid-replacement", [replacement], :cash)
    assert {:ok, %{totals: totals}} = CardQuery.read(s.owner.id, s.org.id, 15, s.day, s.day)
    assert Enum.any?(totals, &(&1.series == "estimated_loss" and &1.value == 0))
  end

  test "a paid certificate enters cash once; complimentary issue and redemption add no receipts to cash" do
    alias Ritmica.Certificates
    s = studio("certificate-report")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [
        :payments,
        :passes_and_gift_cards,
        :reports_and_payroll
      ])

    p = performer(s)
    shift(s, p)

    {:ok, [booking]} =
      Bookings.book(s.owner.id, s.org.id, "visit", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), p)
      ])

    policy = %{expires_on: nil, partial: true, combine: true}
    attrs = [s.owner.id, s.org.id, "gift", s.customer.id, 150_000, "RUB", policy]
    assert {:ok, free} = apply(Certificates, :issue, attrs)
    assert {:ok, card} = apply(Certificates, :sell, attrs)
    assert card.id != free.id
    assert {:ok, ^card} = apply(Certificates, :sell, attrs)

    assert {:ok, _} =
             Certificates.redeem(s.owner.id, s.org.id, "redeem", card.id, booking, 150_000)

    assert {:ok, %{certificate: %{available_minor: 0}}} =
             Certificates.history(s.owner.id, s.org.id, card.id)

    assert [entry] = Repo.all(Ritmica.Payments.CashEntry)
    assert entry.amount_minor == 150_000

    assert {:ok, %{certificate_id: certificate_id, sale_receipts: [%{id: _}]}} =
             Payments.operation_details(s.owner.id, s.org.id, s.branch.id, entry.attempt_id)

    assert certificate_id == card.id
    day = Ritmica.Scheduling.Calendar.local_date(entry.inserted_at, s.branch)

    assert {:ok, %{totals: [%{series: "certificate_charge", value: 150_000}]}} =
             CardQuery.read(s.owner.id, s.org.id, 60, day, day)

    {:ok, file} = Exports.queue(s.owner.id, s.org.id, 4, day, day)
    assert :ok = Exports.process(s.org.id, file, "generate")
    {:ok, %{bytes: bytes}} = Exports.download(s.owner.id, s.org.id, file)
    {:ok, book} = XlsxReader.open(bytes, source: :binary)
    {:ok, rows} = XlsxReader.sheet(book, "Ritmica")
    assert Enum.count(rows, &(Enum.take(&1, 4) == ["Детализация", "charge", "RUB", 150_000])) == 1
  end

  test "nightly snapshots isolate equal branch IDs in separate studios" do
    alias Ritmica.Reports.Nightly
    a = provisioned_studio("snapshot-a")
    b = provisioned_studio("snapshot-b")
    assert a.branch.id == b.branch.id
    for s <- [a, b], do: Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    at = Nightly.cutoff(DateTime.utc_now())

    assert :ok =
             Nightly.perform(%Oban.Job{
               args: %{
                 "org" => a.org.id,
                 "branch" => a.branch.id,
                 "cutoff" => DateTime.to_iso8601(at)
               }
             })

    today = DateTime.to_date(at)

    assert {:ok, %{state: :no_history, nightly_cutoffs: cutoffs}} =
             CardQuery.read(a.owner.id, a.org.id, 30, today, today)

    assert cutoffs[a.branch.id] == DateTime.to_iso8601(at)
    assert {:ok, %{state: :updating}} = CardQuery.read(b.owner.id, b.org.id, 30, today, today)
    assert {:error, _} = CardQuery.read(b.owner.id, a.org.id, 30, today, today)
  end

  test "catalog queries run in a provisioned studio and preserve empty data states" do
    s = provisioned_studio("new-card-queries")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [
        :reports_and_payroll,
        :payments,
        :passes_and_gift_cards,
        :crm,
        :advertising
      ])

    for %{number: number} <- Catalog.search() do
      assert {:ok, %{rows: [], comparison: %{state: _}}} =
               CardQuery.read(s.owner.id, s.org.id, number, s.day, s.day)
    end
  end

  test "named board grants, private preset selection and stale tabs" do
    s = studio("report-board")
    {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    admin = account("Viewer")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    {:ok, board} = Boards.create(s.owner.id, s.org.id, "Касса")
    assert {:error, :not_found} = Boards.read(admin.id, s.org.id, board.id)
    {:ok, board} = Boards.share(s.owner.id, s.org.id, board.id, board.revision, admin.id, :viewer)

    assert {:error, :forbidden} =
             Boards.save(admin.id, s.org.id, board.id, board.revision, %{name: "Скрыто"})

    card = %{"number" => 4, "width" => "1/2", "hidden" => false}
    foreign = add_branch(s)

    goal = %{
      "number" => 4,
      "unit" => "RUB",
      "series" => "charge",
      "period" => "month",
      "start" => "2026-05-01",
      "target" => 300_000
    }

    attrs = %{
      cards: [card],
      goals: [goal],
      presets: %{
        "локация" => %{"branch_ids" => [s.branch.id]},
        "чужой" => %{"branch_ids" => [foreign.id]}
      }
    }

    {:ok, next} = Boards.save(s.owner.id, s.org.id, board.id, board.revision, attrs)

    assert {:error, :stale_revision} =
             Boards.save(s.owner.id, s.org.id, board.id, board.revision, %{cards: []})

    {:ok, _} = Boards.select_preset(admin.id, s.org.id, board.id, "локация")
    assert {:ok, %{preset: nil}} = Boards.read(s.owner.id, s.org.id, board.id)

    assert {:ok, %{board: %{cards: [^card]}, preset: "локация"}} =
             Boards.read(admin.id, s.org.id, board.id)

    {:ok, _} = Boards.select_preset(admin.id, s.org.id, board.id, "чужой")

    assert {:error, :not_found} =
             Boards.card(admin.id, s.org.id, board.id, 4, ~D[2026-05-01], ~D[2026-05-31])

    {:ok, _} = Boards.select_preset(admin.id, s.org.id, board.id, "локация")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll, :payments])

    assert {:ok, %{goals: [%{reason: :different_filters}]}} =
             Boards.card(admin.id, s.org.id, board.id, 4, ~D[2026-05-01], ~D[2026-05-31])

    {:ok, next} = Boards.share(s.owner.id, s.org.id, board.id, next.revision, admin.id, :editor)

    assert {:ok, %{cards: []}} =
             Boards.save(admin.id, s.org.id, board.id, next.revision, %{cards: []})
  end
end
