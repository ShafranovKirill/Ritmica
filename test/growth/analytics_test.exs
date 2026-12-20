defmodule Ritmica.AnalyticsTest do
  use Ritmica.DataCase, async: false

  defp measure_report(fun) do
    {result, _, qs} = Ritmica.QueryProbe.capture(fun, self())
    assert length(qs) <= 15
    assert fun.() == result
    result
  end

  import Ritmica.SchedulingFixtures
  import Ecto.Query

  alias Ritmica.{Analytics, Bookings, ClientLogin, PublicBooking, Publication}
  alias Ritmica.Analytics.{Attribution, Delivery, Worker, Yandex}
  alias Ritmica.Scheduling.Booking

  defmodule Provider do
    def upload(connection, conversion), do: Process.get(:upload).(connection, conversion)
    def find_upload(connection, comment), do: Process.get(:lookup).(connection, comment)
    def status(_, "123"), do: :processed
    def costs(connection, job), do: Process.get(:costs).(connection, job)
  end

  setup do
    previous = Application.get_env(:ritmica, :analytics_adapter)
    Application.put_env(:ritmica, :analytics_adapter, Provider)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :analytics_adapter, previous),
        else: Application.delete_env(:ritmica, :analytics_adapter)
    end)

    :ok
  end

  test "public attribution survives login and transfer, and a lost response is reconciled without a new send" do
    a = setup_studio("metrics-one", 11)
    b = setup_studio("metrics-two", 22)

    {:ok, flow} =
      ClientLogin.begin(a.s.org.slug, %{
        "attribution" => %{"campaign_id" => "701", "ClientID" => "123456", "phone" => "private"},
        "consents" => %{"analytics" => true}
      })

    assert {:ok, [original]} =
             PublicBooking.book(
               a.s.org.slug,
               flow.token,
               "conversion",
               booking_request(a, ~T[09:00:00], %{"consents" => %{"analytics" => true}})
             )

    assert {:ok, [^original]} =
             PublicBooking.book(
               a.s.org.slug,
               flow.token,
               "conversion",
               booking_request(a, ~T[09:00:00], %{"consents" => %{"analytics" => true}})
             )

    assert {:ok, [second]} =
             PublicBooking.book(
               b.s.org.slug,
               nil,
               "conversion",
               booking_request(b, ~T[09:00:00], %{
                 "consents" => %{"analytics" => true},
                 "attribution" => %{"campaign_id" => "701", "yclid" => "456"}
               })
             )

    assert {:ok, [_]} =
             PublicBooking.book(
               a.s.org.slug,
               flow.token,
               "excluded",
               booking_request(a, ~T[15:00:00], %{
                 "phone" => "+79998765433",
                 "consents" => %{"analytics" => false}
               })
             )

    assert Repo.get!(Booking, original).status == :confirmed
    assert Repo.get!(Booking, second).status == :confirmed
    [first, other] = Repo.all(from(d in Delivery, order_by: d.id))
    assert first.organization_id == a.s.org.id
    assert other.organization_id == b.s.org.id

    Process.put(:upload, fn connection, conversion ->
      assert connection.counter_id == 11
      assert %{column: "ClientID", visitor: "123456", goal: "booking"} = conversion
      Process.put(:external_comment, conversion.comment)
      raise "interrupted after provider success"
    end)

    assert_raise RuntimeError, "interrupted after provider success", fn ->
      job(:delivery_id, first)
    end

    assert Repo.get!(Delivery, first.id).status == :sending

    Repo.update_all(from(d in Delivery, where: d.id == ^first.id),
      set: [updated_at: DateTime.add(DateTime.utc_now(), -40)]
    )

    Process.put(:lookup, fn connection, comment ->
      assert connection.counter_id == 11 and comment == Process.get(:external_comment)
      {:ok, "123"}
    end)

    assert {:snooze, 60} = job(:delivery_id, first)
    assert :ok = job(:delivery_id, first)
    assert :ok = job(:delivery_id, first)
    assert Repo.get!(Delivery, first.id).status == :processed

    Process.put(:upload, fn connection, conversion ->
      assert connection.counter_id == 22 and conversion.visitor == "456"
      {:error, :rejected}
    end)

    assert :ok = job(:delivery_id, other)
    assert Repo.get!(Delivery, other.id).status == :failed
    assert Repo.get!(Booking, second).status == :confirmed

    assert {:ok, [moved]} =
             Bookings.reschedule(
               a.s.owner.id,
               a.s.org.id,
               "move-metric",
               original,
               selection(a.s, moment(a.s, ~T[11:00:00]), a.p)
             )

    assert %Attribution{origin_booking_id: ^original} = Repo.get!(Attribution, moved)
    assert Repo.aggregate(Delivery, :count) == 2

    Repo.update_all(from(b in Booking, where: b.id == ^moved),
      set: [
        starts_at: DateTime.add(DateTime.utc_now(), -3600),
        ends_at: DateTime.add(DateTime.utc_now(), -1800)
      ]
    )

    assert {:ok, _} = Bookings.complete(a.s.owner.id, a.s.org.id, "attended", moved, "visited")
    assert Repo.aggregate(Delivery, :count) == 3
  end

  test "Direct costs replace an entire period, preserve current reports on failure and give exact CPA" do
    a = setup_studio("direct-one", 33)

    date =
      DateTime.utc_now() |> DateTime.shift_zone!(a.connection.time_zone) |> DateTime.to_date()

    assert {:ok, [_]} =
             PublicBooking.book(
               a.s.org.slug,
               nil,
               "direct-first",
               booking_request(a, ~T[09:00:00], %{
                 "consents" => %{"analytics" => true},
                 "attribution" => %{"campaign_id" => "701", "ClientID" => "123"}
               })
             )

    Process.put(:costs, fn connection, _ ->
      assert connection.id == a.connection.id

      {:ok,
       [
         %{day: date, campaign_ref: 701, campaign_name: "Pilot", amount_minor: 12_300},
         %{day: date, campaign_ref: 702, campaign_name: "No visits", amount_minor: 800}
       ]}
    end)

    assert {:ok, import_job} = Analytics.import_costs(a.s.owner.id, a.s.org.id, date, date)
    assert {:ok, ^import_job} = Analytics.import_costs(a.s.owner.id, a.s.org.id, date, date)
    assert :ok = job(:import_id, import_job)
    assert :ok = job(:import_id, import_job)

    assert {:ok,
            %{
              campaigns: [
                %{spend_minor: 12_300, confirmed: 1, cpa_minor: cpa},
                %{spend_minor: 800, cpa_minor: nil}
              ]
            }} =
             measure_report(fn ->
               Analytics.report(a.s.owner.id, a.s.org.id, a.connection.id, date, date)
             end)

    assert Decimal.equal?(cpa, 12_300)

    {:ok, _} =
      Ritmica.Organizations.set_blocks(a.s.operator.id, a.s.org.id, [
        :advertising,
        :reports_and_payroll,
        :payments,
        :online_booking
      ])

    for n <- [21, 23] do
      assert {:ok,
              %{spend_coverage: :complete, totals: [%{series: "direct_spend", value: 13_100}]}} =
               Ritmica.Reports.CardQuery.read(a.s.owner.id, a.s.org.id, n, date, date)
    end

    assert {:ok,
            %{
              totals: [%{series: "marked_campaign/booked", value: 1}],
              external_steps: %{clicks: :source_required}
            }} =
             Ritmica.Reports.CardQuery.read(a.s.owner.id, a.s.org.id, 22, date, date)

    Process.put(:costs, fn _, _ -> {:error, :provider_unavailable} end)
    assert {:ok, retry} = Analytics.import_costs(a.s.owner.id, a.s.org.id, date, date)
    assert {:error, :direct_unavailable} = job(:import_id, retry)

    Process.put(:costs, fn _, _ ->
      {:ok, [%{day: date, campaign_ref: 701, campaign_name: "Pilot", amount_minor: 10_000}]}
    end)

    assert :ok = job(:import_id, retry)

    assert {:ok, %{campaigns: [%{spend_minor: 10_000, cpa_minor: cpa}]}} =
             measure_report(fn ->
               Analytics.report(a.s.owner.id, a.s.org.id, a.connection.id, date, date)
             end)

    assert Decimal.equal?(cpa, 10_000)

    assert {:ok, [%{amount_minor: 12_345}]} = Yandex.parse_costs("2026-12-04\t701\t123.45\r\n")
    assert {:error, :invalid_report} = Yandex.parse_costs("2026-12-04\t701\t123.456\n")

    {:ok, _} = Ritmica.Organizations.set_blocks(a.s.operator.id, a.s.org.id, [:online_booking])

    assert {:error, :block_disabled} =
             Analytics.import_costs(a.s.owner.id, a.s.org.id, date, date)
  end

  test "campaign batches preserve order, empty buckets and the untagged tail" do
    a = setup_studio("batch-refs", 44)
    refs = Enum.to_list(1..250) ++ [nil]

    day = ~D[2026-12-18]

    Repo.insert_all(
      Analytics.Cost,
      for ref <- 1..250 do
        %{
          organization_id: a.s.org.id,
          connection_id: a.connection.id,
          day: day,
          campaign_ref: ref,
          amount_minor: 100
        }
      end
    )

    roots =
      from(c in Analytics.Cost,
        where: c.connection_id == ^a.connection.id and c.campaign_ref == 1,
        select: %{booking_id: c.id, campaign_ref: type(^nil, :integer)}
      )

    rows = Analytics.CampaignReport.rows(a.connection, roots, Date.range(day, day))
    assert %{confirmed: 1, spend_minor: nil} = List.last(rows)
    assert Enum.map(rows, & &1.campaign_id) == refs
    assert Enum.all?(rows, &(&1.revenue == %{} and &1.attended == 0))
  end

  defp setup_studio(slug, counter) do
    s = studio(slug)
    p = performer(s)
    shift(s, p)
    public!(s)

    {:ok, _} =
      Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:online_booking, :advertising])

    {:ok, _} =
      Publication.save_draft(s.owner.id, s.org.id, %{
        "form_type" => nil,
        "consents" => [%{"purpose" => "analytics", "version" => "1", "required" => false}]
      })

    {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)

    {:ok, connection} =
      Analytics.configure(s.owner.id, s.org.id, %{
        counter_id: counter,
        goals: %{"confirmed" => "booking", "completed" => "visit"},
        direct_login: "pilot",
        secret_ref: "TEST",
        time_zone: s.branch.time_zone,
        include_vat: true
      })

    %{s: s, p: p, connection: connection}
  end

  defp booking_request(%{s: s, p: p}, time, extra) do
    attrs = %{
      "name" => "Guest",
      "phone" => "+79998765432",
      "requests" => [
        %{
          "branch_id" => s.branch.id,
          "service_id" => s.service.id,
          "performer_id" => p.id,
          "starts_at" => moment(s, time) |> DateTime.to_iso8601()
        }
      ]
    }

    Map.merge(attrs, extra)
  end

  defp job(key, row) do
    Worker.perform(%Oban.Job{
      args: %{
        Atom.to_string(key) => row.id,
        "version" => 1,
        "organization_id" => row.organization_id
      }
    })
  end
end
