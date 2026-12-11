defmodule Ritmica.ReportCardsTest do
  use Ritmica.DataCase, async: false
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
        "филиал" => %{"branch_ids" => [s.branch.id]},
        "чужой" => %{"branch_ids" => [foreign.id]}
      }
    }

    {:ok, next} = Boards.save(s.owner.id, s.org.id, board.id, board.revision, attrs)

    assert {:error, :stale_revision} =
             Boards.save(s.owner.id, s.org.id, board.id, board.revision, %{cards: []})

    {:ok, _} = Boards.select_preset(admin.id, s.org.id, board.id, "филиал")
    assert {:ok, %{preset: nil}} = Boards.read(s.owner.id, s.org.id, board.id)

    assert {:ok, %{board: %{cards: [^card]}, preset: "филиал"}} =
             Boards.read(admin.id, s.org.id, board.id)

    {:ok, _} = Boards.select_preset(admin.id, s.org.id, board.id, "чужой")

    assert {:error, :not_found} =
             Boards.card(admin.id, s.org.id, board.id, 4, ~D[2026-05-01], ~D[2026-05-31])

    {:ok, _} = Boards.select_preset(admin.id, s.org.id, board.id, "филиал")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:reports_and_payroll, :payments])

    assert {:ok, %{goals: [%{reason: :different_filters}]}} =
             Boards.card(admin.id, s.org.id, board.id, 4, ~D[2026-05-01], ~D[2026-05-31])

    {:ok, next} = Boards.share(s.owner.id, s.org.id, board.id, next.revision, admin.id, :editor)

    assert {:ok, %{cards: []}} =
             Boards.save(admin.id, s.org.id, board.id, next.revision, %{cards: []})
  end
end
