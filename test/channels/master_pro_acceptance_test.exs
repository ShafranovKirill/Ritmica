defmodule Ritmica.MasterProAcceptanceTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Bookings, Catalog, Organizations, Payments, Publication, Reports, Scheduling}
  alias Ritmica.Organizations.{Organization, OwnerSetup}
  alias Ritmica.Scheduling.{Calendar, Journal, Windows}

  @endpoint RitmicaWeb.Endpoint

  defp setup_business(mode) do
    op = operator()
    attrs = %{"email" => "acceptance@example.test", "name" => "Организация"}
    {:ok, id} = OwnerSetup.provision(op.id, "acceptance", attrs, "Acceptance-test-1234")
    actor = Repo.get!(OwnerSetup, id).setup_owner_id
    {:ok, _} = OwnerSetup.select_mode(actor, id, 1, mode)

    {:ok, _} =
      OwnerSetup.finish(actor, id, 2, %{"name" => "Организация", "owner_kind" => "individual"})

    if mode == "pro" do
      {:ok, _} =
        Organizations.create_branch(actor, id, %{
          name: "Филиал",
          address: "Садовая 1",
          time_zone: "Asia/Yekaterinburg"
        })
    end

    {:ok, [branch]} = Organizations.list_branches(actor, id)

    {:ok, cat} =
      Catalog.create_category(actor, id, %{name: "Индивидуальные", format: "individual"})

    {:ok, service} =
      Catalog.create_service(actor, id, %{
        name: "Занятие",
        category_id: cat.id,
        duration_minutes: 60
      })

    s = %{
      operator: op,
      owner: %{id: actor},
      org: Repo.get!(Organization, id),
      branch: branch,
      service: service,
      day: Date.add(Calendar.local_date(DateTime.utc_now(), branch), 7)
    }

    public!(s)
    s
  end

  defp evening(s, p) do
    [
      %{
        kind: :open,
        performer_id: p.id,
        service_ids: [s.service.id],
        starts_at: moment(s, ~T[17:00:00]),
        ends_at: moment(s, ~T[20:00:00])
      }
    ]
  end

  test "Master opens an evening, books, cancels and offers the same start again" do
    s = setup_business("master")
    a = s.owner.id
    org = s.org.id
    {:ok, [p]} = Catalog.list_performers(a, org)
    assert {:error, :mode_restricted} = Catalog.create_performer(a, org, %{name: "Второй"})
    assert {:ok, [^p]} = Catalog.list_performers(a, org)
    offer(s, p, s.branch)
    rows = evening(s, p)
    {:ok, preview} = Windows.preview(a, org, s.branch.id, rows)
    {:ok, [_]} = Windows.apply(a, org, s.branch.id, rows, preview, "evening")

    slots = fn ->
      {:ok, %{slots: slots}} =
        Scheduling.public_availability(s.org.slug, s.branch.id, s.service.id, s.day)

      Enum.map(slots, & &1.starts_at)
    end

    before = slots.()
    start = moment(s, ~T[17:00:00])
    assert start in before

    {:ok, [id]} =
      Bookings.public_book(s.org.slug, "visit", %{name: "Клиент", phone: "+79995551234"}, [
        selection(s, start, p)
      ])

    refute start in slots.()
    {:ok, _} = Bookings.cancel(a, org, "cancel", id, "По запросу")
    assert slots.() == before
  end

  test "Pro published widget books a shift and its journal payment and cancellation reconcile in the report" do
    s = setup_business("pro")
    a = s.owner.id
    org = s.org.id

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, org, [
        :online_booking,
        :group_classes,
        :payments,
        :reports_and_payroll
      ])

    p = performer(s)
    employee = account("Исполнитель")
    grant(s.owner, s.org, employee, :performer, [s.branch])
    grant(s.owner, s.org, account("Администратор"), :admin, [s.branch])
    {:ok, _} = Catalog.link_performer_account(a, org, p.id, employee.id)
    {:ok, cat} = Catalog.create_category(a, org, %{name: "Группы", format: "group"})

    {:ok, group} =
      Catalog.create_service(a, org, %{
        name: "Группа",
        category_id: cat.id,
        service_type: "group",
        capacity: 4,
        duration_minutes: 60
      })

    offer(%{s | service: group}, p, s.branch)
    shift(s, p)
    %{sessions: [_]} = series(%{s | service: group}, p, [moment(s, ~T[14:00:00])])
    assert {:error, :mode_restricted} = Windows.preview(a, org, s.branch.id, evening(s, p))

    assert {:error, :mode_restricted} =
             Windows.apply(a, org, s.branch.id, evening(s, p), [], "manual")

    prefix = Ritmica.OrganizationStorage.studio_prefix(org)
    assert Repo.query!("SELECT count(*) FROM #{prefix}.journal_windows").rows == [[0]]

    {:ok, _} = Publication.save_draft(a, org, %{})

    {:ok, address} =
      Ritmica.SiteAddresses.claim(s.operator.id, org, :custom, "acceptance.example.test")

    {:ok, _} = Ritmica.SiteAddresses.verify(s.operator.id, org, address.id)
    {:ok, _} = Ritmica.SiteAddresses.set_primary(s.operator.id, org, address.id)
    {:ok, page} = Publication.preview(a, org)
    {:ok, _} = Publication.mark_ready(a, org, page.revision)
    {:ok, _} = Publication.publish(s.operator.id, org, page.revision, "widget")

    {:ok, widget} =
      Publication.create_form(a, org, %{
        "name" => "Запись",
        "slug" => "booking",
        "type" => "custom",
        "branch_ids" => [s.branch.id]
      })

    {:ok, %{revision: revision}} =
      Publication.save_draft(
        a,
        org,
        widget.id,
        %{"individual" => Ritmica.Publication.IndividualScenario.defaults()},
        1
      )

    {:ok, _} = Publication.mark_ready(a, org, widget.id, revision, nil)
    {:ok, _} = Publication.publish(s.operator.id, org, widget.id, revision, "published-widget")
    path = "/public/#{s.org.slug}/f/booking"

    html =
      build_conn()
      |> Plug.Conn.put_req_header("accept", "text/html")
      |> get(path <> "?embed=inline")
      |> html_response(200)

    assert html =~ "inline"

    params = %{
      branch_id: s.branch.id,
      week_start: s.day,
      date: s.day,
      view: "time",
      service_id: s.service.id,
      performer_id: p.id,
      starts_at: moment(s, ~T[10:00:00]) |> DateTime.to_iso8601()
    }

    data =
      get(build_conn(), path <> "/availability?" <> URI.encode_query(params))
      |> json_response(200)

    [quote | _] = data["data"]["options"]

    request =
      Map.take(quote, ~w(service_id performer_id starts_at offer_token))
      |> Map.put("branch_id", s.branch.id)

    conn =
      build_conn()
      |> Plug.Conn.put_req_header("idempotency-key", "widget")
      |> post(path <> "/bookings", %{
        "name" => "Клиент",
        "phone" => "+79995551234",
        "requests" => [request]
      })

    [id] = json_response(conn, 200)["data"]
    {:ok, cards} = Journal.list(a, org, s.branch.id, s.day, :day, %{})
    card = Enum.find(cards, &(&1.booking.id == id))
    assert card

    {:ok, _} =
      Ritmica.Scheduling.Visit.mark_attendance(
        a,
        org,
        id,
        card.booking.revision,
        "ack",
        :acknowledged
      )

    {:ok, _} = Payments.charge(a, org, "cash", [id], :cash)
    {:ok, _} = Bookings.cancel(a, org, "cancel", id, "По запросу")
    {:ok, report} = Reports.branch(a, org, s.branch.id, s.day, s.day)

    assert report.revenue["RUB"] == %{
             charged_minor: 150_000,
             refunded_minor: 150_000,
             net_minor: 0
           }

    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:online_booking, :payments])
    assert {:error, :block_disabled} = Reports.branch(a, org, s.branch.id, s.day, s.day)
  end
end
