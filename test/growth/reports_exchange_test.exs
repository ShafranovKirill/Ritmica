defmodule Ritmica.ReportsExchangeTest do
  use Ritmica.DataCase, async: true
  use Oban.Testing, repo: Ritmica.Repo
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, DataExchange, Identity, Payroll, Payments, Reports}

  test "branch cohort reconciles with partial refund and network scope remains owner-only" do
    s = studio("report-studio")

    {:ok, _} =
      Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :reports_and_payroll])

    p = performer(s)
    shift(s, p)
    rule(s, p, %{day: s.day, kind: :break, starts_at: ~T[12:00:00], ends_at: ~T[13:00:00]})

    slots =
      for time <- [~T[09:00:00], ~T[10:00:00], ~T[11:00:00]],
          do: selection(s, moment(s, time), p)

    assert {:ok, [first, _, _] = ids} =
             Bookings.book(s.owner.id, s.org.id, "three", s.customer.id, slots)

    assert {:ok, _} = Payments.charge(s.owner.id, s.org.id, "cash-3", ids, :cash)
    assert {:ok, [_]} = Bookings.cancel(s.owner.id, s.org.id, "refund-one", first, "studio")

    assert {:ok, report} = Reports.branch(s.owner.id, s.org.id, s.branch.id, s.day, s.day)
    assert report.visits == %{cancelled: 1, confirmed: 2}

    assert report.revenue == %{
             "RUB" => %{charged_minor: 450_000, refunded_minor: 150_000, net_minor: 300_000}
           }

    assert report.scheduled_minutes == 660
    assert report.occupied_minutes == 120
    assert {:ok, network} = Reports.network(s.owner.id, s.org.id, s.day, s.day)
    assert network.totals.revenue == report.revenue
    today = Ritmica.Scheduling.Calendar.local_date(DateTime.utc_now(), s.branch)

    assert {:ok, cash} =
             Reports.cash_journal(s.owner.id, s.org.id, today, today, s.branch.time_zone)

    assert cash.totals == report.revenue

    admin = account("Branch admin")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:ok, ^report} = Reports.branch(admin.id, s.org.id, s.branch.id, s.day, s.day)
    assert {:error, :forbidden} = Reports.network(admin.id, s.org.id, s.day, s.day)

    assert {:error, :not_found} =
             Reports.branch(admin.id, s.org.id, add_branch(s).id, s.day, s.day)
  end

  test "the branch cohort starts at local midnight and excludes the next midnight" do
    s = studio("report-local-midnight")
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    trainer = performer(s)
    shift(s, trainer)

    requests =
      for time <- [~T[09:00:00], ~T[10:00:00], ~T[11:00:00], ~T[12:00:00]],
          do: selection(s, moment(s, time), trainer)

    assert {:ok, ids} = Bookings.book(s.owner.id, s.org.id, "local-day", s.customer.id, requests)
    left = moment(s, ~T[00:00:00])
    right = moment(s, ~T[00:00:00], Date.add(s.day, 1))
    refute left == DateTime.new!(s.day, ~T[00:00:00], "Etc/UTC")

    for {id, start} <-
          Enum.zip(ids, [DateTime.add(left, -1), left, DateTime.add(right, -1), right]) do
      Repo.get!(Ritmica.Scheduling.Booking, id)
      |> Ecto.Changeset.change(starts_at: start, ends_at: DateTime.add(start, 30, :minute))
      |> Repo.update!()
    end

    assert {:ok, %{visits: %{confirmed: 2}}} =
             Reports.branch(s.owner.id, s.org.id, s.branch.id, s.day, s.day)

    for day <- [Date.add(s.day, -1), Date.add(s.day, 1)] do
      assert {:ok, %{visits: %{confirmed: 1}}} =
               Reports.branch(s.owner.id, s.org.id, s.branch.id, day, day)
    end
  end

  test "payroll saves an exact versioned accounting calculation without payments" do
    s = studio("payroll-studio")

    assert {:error, :block_disabled} =
             Reports.branch(s.owner.id, s.org.id, s.branch.id, s.day, s.day)

    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll])
    p = performer(s)

    entries = [
      %{kind: :bonus, amount_minor: 500_000, reason: "Extra shift"},
      %{kind: :penalty, amount_minor: 100_000, reason: "Adjustment"}
    ]

    args = [s.owner.id, s.org.id, s.branch.id, p.id, s.day, s.day, 5_000_000, "RUB", entries]
    assert {:ok, statement} = apply(Payroll, :record, args)
    assert %{revision: 1, rule_version: 1, total_minor: 5_400_000} = statement
    assert {:ok, ^statement} = apply(Payroll, :record, args)
    assert {:ok, next} = apply(Payroll, :record, List.replace_at(args, -1, []))
    assert %{revision: 2, total_minor: 5_000_000} = next

    assert {:ok, [^next, ^statement]} =
             Payroll.history(s.owner.id, s.org.id, s.branch.id, s.day, s.day)

    assert Repo.aggregate(Ritmica.Payments.CashEntry, :count) == 0
  end

  test "import rejects a workbook changed after registration" do
    s = studio("import-revision")
    {:ok, bytes} = DataExchange.workbook(:customers, [["First", "+79990001122"]])
    {:ok, other} = DataExchange.workbook(:customers, [["Second", "+79990001133"]])
    {:ok, id} = DataExchange.import_file(s.owner.id, s.org.id, s.branch.id, :customers, bytes)
    file = Repo.get!(DataExchange.Record, id)
    Repo.update!(Ecto.Changeset.change(file, content: other))
    assert [job] = all_enqueued(worker: DataExchange.Worker)
    assert {:cancel, :stale_import} = DataExchange.Worker.perform(job)
    assert Repo.aggregate(Ritmica.Customers.Customer, :count) == 1
  end

  test "XLSX row numbers, replay, booking import and export revocation" do
    s = studio("exchange-studio")
    p = performer(s)
    shift(s, p)
    admin = account("Exporter")
    grant(s.owner, s.org, admin, :admin, [s.branch], view_contacts: true)

    {:ok, file} =
      DataExchange.workbook(:customers, [
        ["Imported", "+79990001122"],
        ["", ""],
        ["Invalid phone", "no"],
        ["Other", "+79990001133"]
      ])

    assert {:ok, id} = DataExchange.import_file(admin.id, s.org.id, s.branch.id, :customers, file)
    worker = DataExchange.Worker
    org = s.org.id

    assert [job] = all_enqueued(worker: worker)
    assert %{"version" => 1, "organization_id" => ^org, "file_id" => ^id} = job.args
    assert {:cancel, :unsupported_job} = worker.perform(%{job | args: %{"file_id" => id}})
    assert :ok = DataExchange.Worker.perform(job)
    assert :ok = DataExchange.Worker.perform(job)

    assert {:ok, ^id} =
             DataExchange.import_file(admin.id, s.org.id, s.branch.id, :customers, file)

    assert {:ok, %{"status" => "complete", "rows" => rows}} =
             DataExchange.import_result(admin.id, s.org.id, id)

    assert %{
             "2" => %{"id" => customer_id},
             "4" => %{"error" => "invalid_phone"},
             "5" => %{"id" => _}
           } = rows

    refute Map.has_key?(rows, "3")
    assert Repo.aggregate(Ritmica.Customers.Customer, :count) == 3

    starts = moment(s, ~T[09:00:00]) |> DateTime.to_iso8601()

    {:ok, file} =
      DataExchange.workbook(:bookings, [
        [to_string(customer_id), to_string(s.service.id), to_string(p.id), starts, ""],
        ["no"]
      ])

    alias Ritmica.Scheduling.Projection
    assert {:ok, :registered} = Projection.register_day(s.org.id, s.branch.id, p.id, s.day)
    day = Repo.get_by!(Projection, organization_id: s.org.id, performer_id: p.id, day: s.day)
    assert {:ok, id} = DataExchange.import_file(admin.id, s.org.id, s.branch.id, :bookings, file)
    assert :ok = DataExchange.process(s.org.id, id)
    assert Repo.reload!(day).revision == day.revision + 1
    assert :ok = DataExchange.process(s.org.id, id)

    assert Repo.reload!(day).revision == day.revision + 1

    assert {:ok, %{"rows" => %{"2" => %{"id" => booking_id}, "3" => %{"error" => "invalid_id"}}}} =
             DataExchange.import_result(admin.id, s.org.id, id)

    {:ok, [space]} = Ritmica.Spaces.list_spaces(admin.id, s.org.id, s.branch.id)

    Repo.get!(Ritmica.Scheduling.Booking, booking_id)
    |> Ecto.Changeset.change(space_id: space.id)
    |> Repo.update!()

    assert {:ok, exports} =
             DataExchange.prepare_export(admin.id, s.org.id, s.branch.id, :bookings)

    assert {:ok, %{bytes: bytes}} = DataExchange.download(admin.id, s.org.id, exports)
    assert {:ok, book} = XlsxReader.open(bytes, source: :binary)
    assert {:ok, [headers, row]} = XlsxReader.sheet(book, "Ritmica")
    assert "booking_id" in headers and "confirmed" in row
    assert List.last(headers) == "Пространство"
    assert List.last(row) == space.name
    assert {:ok, _} = Identity.revoke_member(s.owner.id, s.org.id, admin.id)
    assert {:error, :forbidden} = DataExchange.download(admin.id, s.org.id, exports)
  end
end
