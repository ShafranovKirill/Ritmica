defmodule Ritmica.ProPersonalScheduleTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.{
    Bookings,
    Customers,
    OrganizationStorage,
    Organizations,
    Payments,
    Publication,
    PublicBooking,
    Repo,
    Scheduling,
    SiteAddresses
  }

  alias Ritmica.Organizations.OwnerSetup
  alias Ritmica.Scheduling.{BookingEditor, BookingWeek, Groups, Session}

  @endpoint RitmicaWeb.Endpoint

  setup do
    capture_workplace_mail()
    s = provisioned_studio("pro-personal-schedule")
    profile = Repo.get!(OwnerSetup, s.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
    )

    {:ok, [default]} = Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Тестовая улица, 1",
        spaces: [%{id: default.id, name: "Кабинет"}]
      })

    s = Map.put(s, :space_id, default.id)
    person = performer(s)
    shift(s, person)

    %{s: s, p: person, base: "/panel/companies/#{s.org.id}/locations/#{s.branch.id}"}
  end

  test "Pro schedule groups navigation in the standard sidebar and exposes quick links",
       %{s: s, base: base} do
    conn = staff_conn(s.owner, "personal-schedule-navigation@example.test")
    {:ok, view, _} = live(conn, base <> "/journal?day=#{s.day}")

    refute has_element?(view, "#work-nav-schedule > a")

    assert has_element?(
             view,
             "#work-nav-schedule.is-active .work-nav-disclosure details[open] > summary.work-nav-item",
             "Расписание"
           )

    assert has_element?(
             view,
             "#work-nav-schedule .work-nav-children a[href='#{base}/journal'][aria-current=page]",
             "Журнал записей"
           )

    assert has_element?(
             view,
             "#work-nav-schedule a[data-schedule-section=work_schedule]",
             "График работы"
           )

    refute has_element?(view, "#work-nav-schedule a", "Групповые занятия")

    {:ok, personal, _} = live(conn, base <> "/personal-schedule?day=#{s.day}")

    assert has_element?(
             personal,
             "#work-nav-schedule a[aria-current=page]",
             "Персональные занятия"
           )

    render_click(element(personal, "#work-account-menu button[phx-value-enabled=true]"))

    refute has_element?(personal, ".branch-quick-panel #work-nav-schedule")

    assert has_element?(
             personal,
             ".branch-panel-grid a[aria-label='Персональные занятия'][href='#{base}/personal-schedule'][aria-current=page]"
           )

    refute has_element?(personal, ".branch-panel-grid a[aria-label='Групповые занятия']")
    assert has_element?(personal, "#work-nav-journal a[href='#{base}/journal']")
    refute has_element?(personal, "#work-nav-journal a[aria-current]")

    render_click(with_target(personal, "#workplace-sidebar"), "panel-favorite", %{
      "key" => "personal_schedule",
      "selected" => "true"
    })

    assert has_element?(personal, "#work-nav-favorites a[href='#{base}/personal-schedule']")
    refute has_element?(personal, "#work-nav-favorites details[open]")
    refute has_element?(personal, "#work-nav-favorites a[aria-current=page]")

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])

    {:ok, scheduled, _} = live(conn, base <> "/journal?day=#{s.day}")

    for {position, label, href} <- [
          {1, "График сотрудников", base <> "/work-schedule"},
          {2, "Записать на услугу", base <> "/journal?new=1"},
          {3, "Групповые занятия", base <> "/groups"},
          {4, "Персональные занятия", base <> "/personal-schedule"}
        ] do
      assert has_element?(
               scheduled,
               ".branch-panel-grid > a:nth-child(#{position})[aria-label='#{label}'][href='#{href}']"
             )
    end

    refute has_element?(scheduled, ".branch-panel-grid > a:nth-child(5)")

    assert has_element?(
             scheduled,
             "#work-nav-journal a[href='#{base}/journal'][aria-current=page]"
           )

    refute has_element?(scheduled, "#work-nav-favorites details[open]")
    assert has_element?(scheduled, "#work-nav-favorites a[href='#{base}/journal']")
    refute has_element?(scheduled, "#work-nav-favorites a[aria-current=page]")

    {:ok, groups, _} = live(conn, base <> "/groups")
    assert has_element?(groups, ".branch-panel-grid a[href='#{base}/groups'][aria-current=page]")
    refute has_element?(groups, "#work-nav-journal a[aria-current]")
  end

  test "a new personal series can be created before a client is booked in the journal",
       %{s: s, p: p, base: base} do
    conn = staff_conn(s.owner, "personal-schedule-workspace@example.test")
    {:ok, personal, _} = live(conn, base <> "/personal-schedule?day=#{s.day}")

    assert has_element?(personal, "#group-title", "Серии персональных занятий")
    assert has_element?(personal, "#group-search input[type=search]")
    refute has_element?(personal, "#group-schedule-filters input[name=search]")
    assert has_element?(personal, ".group-list-filters #group-filter-trigger + .journal-days")

    assert has_element?(
             personal,
             ".group-list-filters > #group-create.schedule-create",
             "Создать серию"
           )

    refute has_element?(personal, ".admin-page-heading #group-create")
    render_click(element(personal, "#group-create"))
    assert assert_patch(personal) =~ "schedule=1"

    assert has_element?(
             personal,
             "#group-schedule-dialog[data-return-focus='group-create']",
             "Создать персональное расписание"
           )

    row = "1"
    assert has_element?(personal, "#group-schedule-options .schedule-editor-people")
    refute has_element?(personal, "[phx-click=add-row]")

    assert {:error, :invalid_requests} =
             Groups.create(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               Map.put(series_attrs(s, p), :customers, [s.customer.id, s.customer.id]),
               "two-clients"
             )

    fields = %{
      "service" => to_string(s.service.id),
      "first" => to_string(s.day),
      "last" => to_string(s.day),
      "rows" => %{
        row => %{
          "trainer" => to_string(p.id),
          "start" => "10:00",
          "end" => "10:30",
          "space_id" => to_string(s.space_id)
        }
      }
    }

    render_submit(element(personal, "#group-series-form"), fields)

    assert assert_patch(personal) =~ "series="
    assert has_element?(personal, "#group-schedule-dialog.schedule-series-drawer")
    assert render(personal) =~ "Расписание создано."

    assert {:ok, [%{guests: []} = row]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{}, :personal)

    assert row.series.kind == :personal

    assert {:ok, %{dates: [%{session: slot, guest: nil}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, row.series.id, :personal)

    render_click(element(personal, "#group-series-tab-history"))
    assert has_element?(personal, ".schedule-history", "Расписание создано")
    render_click(element(personal, "#group-series-tab-dates"))
    render_click(element(personal, "#group-session-#{slot.id}"))
    render_click(element(personal, "#schedule-session-tab-history"))
    assert has_element?(personal, ".schedule-history", "Занятие создано")
    render_click(element(personal, "#schedule-session-tab-details"))
    assert has_element?(personal, "#schedule-session-tab-details[aria-current=page]", "Клиент")

    assert slot.public_booking_mode == :hidden

    request =
      selection(s, slot.starts_at, p)
      |> Map.merge(%{duration_minutes: 30, comment: "Нужен коврик"})

    assert {:ok, [booking_id]} =
             BookingEditor.create(s.owner.id, s.org.id, "book-existing-window", s.customer.id, [
               request
             ])

    {:ok, booking} =
      OrganizationStorage.run(s.org.id, fn ->
        {:ok, Repo.get!(Ritmica.Scheduling.Booking, booking_id)}
      end)

    assert booking.session_id == slot.id
    assert booking.comment == "Нужен коврик"

    {:ok, list, _} = live(conn, base <> "/personal-schedule?day=#{s.day}")

    assert has_element?(
             list,
             "#personal-schedule-list table tbody td.schedule-customer a",
             s.customer.name
           )

    refute has_element?(list, "#personal-schedule-list .schedule-room")

    for term <- [s.customer.name, "8 (999) 123 45 67", String.upcase(s.service.name)] do
      list |> form("#group-search", search: term) |> render_change()
      assert has_element?(list, "#personal-schedule-list .schedule-customer", s.customer.name)
    end

    {:ok, journal, _} = live(conn, base <> "/journal?day=#{s.day}")
    refute has_element?(journal, "#journal-personal-schedule")
    assert has_element?(journal, "#journal-slot-new-personal")
    assert render(journal) =~ "Персональное занятие"

    assert {:ok, %{dates: [%{session: %{id: slot_id}, guest: guest}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, row.series.id, :personal)

    assert slot_id == slot.id
    assert guest.customer_id == s.customer.id
    assert render(journal) =~ s.customer.name
    refute has_element?(journal, "#open-group-#{slot.id}")

    # A visit can belong to a series without having been opened from that series.
    params = %{
      "day" => to_string(s.day),
      "performer" => to_string(p.id),
      "view" => "week",
      "scale" => "10",
      "color" => "space"
    }

    path = RitmicaWeb.JournalPaths.journal_path(s.org.id, s.branch.id, params)
    render_patch(journal, path)
    render_hook(journal, "calendar-open", %{"id" => to_string(booking_id)})
    assert_patch(journal, RitmicaWeb.JournalPaths.visit_path(s.org.id, booking_id, params))
    journal |> element("#visit-sheet [data-close-visit]") |> render_click()
    assert_patch(journal, path)
    refute has_element?(journal, "#visit-sheet, #group-schedule-dialog")

    origin = %{"day" => to_string(s.day), "series_dialog" => "dates"}

    visit_path =
      RitmicaWeb.JournalPaths.visit_path(
        s.org.id,
        booking_id,
        Map.merge(origin, %{"from_group" => "1", "from_personal" => "1"})
      )

    {:ok, from_series, _} = live(conn, visit_path)

    return_path =
      RitmicaWeb.GroupNavigation.session_path(s.org.id, s.branch.id, slot.id, origin, :personal)

    assert has_element?(from_series, "#visit-sheet [data-close-visit][href='#{return_path}']")
  end

  defp add_second_room(s) do
    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               spaces: [%{name: "Второй кабинет"}]
             })
  end

  test "space day counts an empty personal session once until the session itself is removed", %{
    s: s,
    p: p,
    base: base
  } do
    attrs =
      update_in(series_attrs(s, p), [:sessions], fn rows ->
        Enum.map(rows, &Map.put(&1, :space_id, s.space_id))
      end)

    series = legacy_personal_series(s, attrs)
    add_second_room(s)
    conn = staff_conn(s.owner, "personal-space@example.test")
    path = base <> "/journal?day=#{s.day}&grouping=spaces"

    snapshot = fn ->
      {:ok, view, _} = live(conn, path)

      [data] =
        render(view)
        |> LazyHTML.from_document()
        |> LazyHTML.query("#journal-calendar")
        |> LazyHTML.attribute("data-calendar")

      Jason.decode!(data)
    end

    assert %{"events" => [%{"id" => "personal-window-" <> _}], "spaceLoads" => [%{"used" => 1}]} =
             snapshot.()

    {:ok, %{dates: [%{session: slot}]}} =
      Groups.series(s.owner.id, s.org.id, s.branch.id, series, :personal)

    {:ok, [booking]} =
      Bookings.book(s.owner.id, s.org.id, "space-attach", s.customer.id, [
        %{branch_id: s.branch.id, session_id: slot.id}
      ])

    assert %{"events" => [%{"id" => event}], "spaceLoads" => [%{"used" => 1}]} = snapshot.()
    assert event == to_string(booking)

    {:ok, [_]} =
      Bookings.cancel(s.owner.id, s.org.id, "space-remove", booking, "Client cancelled")

    assert %{"events" => [%{"id" => "personal-window-" <> _}], "spaceLoads" => [%{"used" => 1}]} =
             snapshot.()

    alias Ritmica.ShiftCancellations
    {:ok, preview} = ShiftCancellations.preview_session(s.owner.id, s.org.id, slot.id, "Closed")
    scope = {:bulk_cancel, s.org.id, preview.id, preview.digest}
    hash = :crypto.hash(:sha256, :erlang.term_to_binary({s.owner.id, scope}, [:deterministic]))
    purpose = "confirm:" <> Base.url_encode64(hash, padding: false)
    proof = Phoenix.Token.sign(RitmicaWeb.Endpoint, "workplace operation", {s.owner.id, purpose})

    assert {:ok, _} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, preview.id, preview.digest, proof)

    assert {:ok, _} =
             OrganizationStorage.run(s.org.id, fn -> ShiftCancellations.process(preview.id) end)

    assert %{"spaceLoads" => []} = snapshot.()
  end

  test "a personal slot appears once in ordinary availability and is booked through the same selection, then reopens",
       %{s: s, p: p} do
    public!(s)
    attrs = series_attrs(s, p)

    id = legacy_personal_series(s, attrs)

    assert {:ok, %{dates: [%{session: %Session{} = slot}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)

    assert slot.capacity == 1

    assert {:ok, [choice]} = public_choices(s, p)
    assert choice.duration_minutes == 45

    request = %{
      branch_id: s.branch.id,
      service_id: s.service.id,
      performer_id: p.id,
      starts_at: slot.starts_at
    }

    assert {:error, {:unavailable, [_]}} =
             BookingEditor.create(
               s.owner.id,
               s.org.id,
               "wrong-personal-duration",
               s.customer.id,
               [
                 Map.put(request, :duration_minutes, 30)
               ]
             )

    assert {:error, {:unavailable, [_]}} =
             BookingEditor.create(s.owner.id, s.org.id, "overlapping-repeat", s.customer.id, [
               request,
               %{request | starts_at: DateTime.add(slot.starts_at, 15, :minute)}
             ])

    assert {:ok, [_]} = public_choices(s, p)

    assert {:ok, [booking]} =
             Bookings.book(s.owner.id, s.org.id, "book-personal", s.customer.id, [request])

    assert {:ok, []} = public_choices(s, p)

    assert {:ok, other} =
             Customers.create(s.owner.id, s.org.id, s.branch.id, %{
               name: "Other",
               phone: "+79998887766"
             })

    assert {:error, {:unavailable, _}} =
             Bookings.book(s.owner.id, s.org.id, "book-personal-taken", other.id, [request])

    assert {:ok, %{dates: [%{guest: %{id: ^booking}, seats: 1}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)

    assert {:ok, [_]} =
             Bookings.cancel(s.owner.id, s.org.id, "cancel-personal", booking, "Client cancelled")

    assert {:ok, [_]} = public_choices(s, p)

    assert {:ok, _} =
             Groups.set_public_booking_mode(
               s.owner.id,
               s.org.id,
               s.branch.id,
               slot.id,
               :hidden,
               :personal
             )

    assert {:ok, []} = public_choices(s, p)

    assert {:ok, %{slots: options}} =
             Ritmica.Scheduling.availability(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               s.day
             )

    assert Enum.count(options, &(DateTime.compare(&1.starts_at, slot.starts_at) == :eq)) == 1
  end

  test "the published personal flow books the existing held place with its signed terms", %{
    s: s,
    p: p
  } do
    public!(s)
    address = SiteAddresses.permanent(s.org.id)

    Repo.update!(
      Ecto.Changeset.change(address,
        dns: :verified,
        https: :verified,
        verified_at: DateTime.utc_now()
      )
    )

    assert {:ok, page} =
             Publication.create_form(s.owner.id, s.org.id, %{
               "name" => "Классика",
               "slug" => "classic",
               "type" => "classic"
             })

    assert {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, page.id, 1, nil)

    assert {:ok, _} =
             Publication.publish(s.operator.id, s.org.id, page.id, 1, "personal-classic", nil)

    id = legacy_personal_series(s, series_attrs(s, p))

    assert {:ok, %{dates: [%{session: slot}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)

    form = {s.org.slug, {:slug, "classic"}, nil}

    assert {:ok, %{options: [quote]}} =
             PublicBooking.availability(form, %{
               "view" => "time",
               "week_start" => Date.to_iso8601(s.day),
               "date" => Date.to_iso8601(s.day),
               "starts_at" => DateTime.to_iso8601(slot.starts_at),
               "branch_id" => s.branch.id,
               "service_id" => s.service.id,
               "performer_id" => p.id
             })

    assert quote.duration_minutes == 45
    refute Map.has_key?(quote, :personal_session_id)

    assert {:ok, {_, _, _, %{personal_session_id: bound}}} =
             Ritmica.Signing.verify("classic booking offer", quote.offer_token, max_age: 900)

    assert bound == slot.id

    assert {:ok, :available} =
             Publication.Journal.explain_window(
               s.owner.id,
               s.org.id,
               s.branch.id,
               p.id,
               s.service.id,
               slot.starts_at,
               page.id
             )

    assert {:ok, %{slots: slots}} =
             PublicBooking.availability(form, %{
               "branch_id" => s.branch.id,
               "service_id" => s.service.id,
               "date" => Date.to_iso8601(s.day)
             })

    assert Enum.any?(
             slots,
             &(&1.starts_at == slot.starts_at and &1.duration_minutes == quote.duration_minutes)
           )

    request = %{
      "branch_id" => s.branch.id,
      "service_id" => s.service.id,
      "performer_id" => p.id,
      "starts_at" => DateTime.to_iso8601(quote.starts_at),
      "offer_token" => quote.offer_token
    }

    payload = %{"name" => "Гость", "phone" => "+79995554433", "requests" => [request]}

    assert {:ok, [booking]} = PublicBooking.book(form, nil, "first-public-personal", payload)

    assert {:error, :offer_changed} =
             PublicBooking.book(form, nil, "second-public-personal", %{
               payload
               | "phone" => "+79995554455"
             })

    assert {:ok, %{dates: [%{guest: %{id: ^booking}, seats: 1}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)

    account = account("Customer history")

    {:ok, customer} =
      OrganizationStorage.run(s.org.id, fn ->
        booked = Repo.get!(Ritmica.Scheduling.Booking, booking)
        client = Repo.get!(Ritmica.Customers.Customer, booked.customer_id)
        {:ok, Repo.update!(Ecto.Changeset.change(client, account_id: account.id))}
      end)

    assert {:ok, [%{id: ^booking, session_id: nil, series_kind: :personal}]} =
             Ritmica.Scheduling.Journal.own_history(
               {:customer, account.id},
               s.org.id,
               customer.id
             )
  end

  test "a personal series with a client books every date and aggregates actual payments only for finance-enabled roles",
       %{s: s, p: p} do
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:payments])
    attrs = series_attrs(s, p)

    attrs = %{
      attrs
      | sessions:
          attrs.sessions ++
            [
              %{
                starts_at: moment(s, ~T[13:00:00]),
                ends_at: moment(s, ~T[13:45:00]),
                performer_id: p.id,
                capacity: 1
              }
            ]
    }

    attrs = Map.put(attrs, :customers, [s.customer.id])

    assert {:ok, [id]} =
             Groups.create(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               attrs,
               "personal-with-client"
             )

    assert {:ok, [%{payment_status: :unpaid, guests: [first, second]}]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{}, :personal)

    assert first.phone == s.customer.phone

    assert {:ok, _} =
             Payments.charge(s.owner.id, s.org.id, "personal-first-payment", [first.id], :cash)

    assert {:ok, [%{payment_status: :partial}]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{}, :personal)

    assert {:ok, _} =
             Payments.charge(s.owner.id, s.org.id, "personal-second-payment", [second.id], :cash)

    assert {:ok, [%{payment_status: :paid}]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{}, :personal)

    admin = account("Restricted")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    assert {:ok, [%{payment_status: nil, guests: [%{phone: nil}, %{phone: nil}]}]} =
             Groups.schedules(admin.id, s.org.id, s.branch.id, %{}, :personal)

    assert {:error, :block_disabled} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)
  end

  test "mixed Pro studios never show or change an individual appointment through group paths", %{
    s: s,
    p: p
  } do
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])

    personal = legacy_personal_series(s, series_attrs(s, p))

    assert {:ok, category} =
             Ritmica.Catalog.create_category(s.owner.id, s.org.id, %{
               name: "Группы",
               format: "group"
             })

    assert {:ok, service} =
             Ritmica.Catalog.create_service(s.owner.id, s.org.id, %{
               name: "Групповая растяжка",
               category_id: category.id,
               service_type: "group",
               duration_minutes: 30,
               capacity: 4
             })

    offer(%{s | service: service}, p, s.branch)

    attrs = %{
      name: service.name,
      sessions: [%{starts_at: moment(s, ~T[14:00:00]), performer_id: p.id, capacity: 4}]
    }

    assert {:ok, [group]} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, service.id, attrs, "mixed-group")

    assert {:ok, [%{series: %{id: ^group}}]} = Groups.schedules(s.owner.id, s.org.id, s.branch.id)

    assert {:ok, [%{series: %{id: ^personal}}]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{}, :personal)

    assert {:ok, %{dates: [%{session: slot}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, personal, :personal)

    assert {:error, :not_found} = Groups.session(s.owner.id, s.org.id, s.branch.id, slot.id)

    assert {:error, :not_found} =
             Groups.set_public_booking_mode(s.owner.id, s.org.id, s.branch.id, slot.id, :hidden)

    assert {:error, :not_found} =
             Groups.add(
               s.owner.id,
               s.org.id,
               personal,
               [%{starts_at: moment(s, ~T[16:00:00]), performer_id: p.id, capacity: 4}],
               "wrong-kind-add"
             )
  end

  test "an empty series can be edited, copied and deleted",
       %{s: s, p: p, base: base} do
    attrs =
      series_attrs(s, p)
      |> Map.put(:comment, "Подготовить кабинет")
      |> Map.update!(
        :sessions,
        &Enum.map(&1, fn slot -> Map.put(slot, :public_booking_mode, :hidden) end)
      )

    id = legacy_personal_series(s, attrs)

    conn = staff_conn(s.owner, "personal-copy@example.test")
    {:ok, list, _} = live(conn, base <> "/personal-schedule?day=#{s.day}")
    render_click(element(list, "#personal-copy-#{id}"))
    assert has_element?(list, "#group-schedule-dialog", "Скопировать персональное расписание")
    assert has_element?(list, ~s(#group-start-1[value="10:00"]))
    refute has_element?(list, "#group-capacity-1")
    week = Date.add(s.day, 7)

    render_submit(element(list, "#group-series-form"), %{
      "first" => to_string(week),
      "last" => to_string(week)
    })

    assert render(list) =~ "Расписание создано."

    assert {:ok, [copied, _]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{}, :personal)

    assert copied.series.comment == attrs.comment
    assert copied.guests == []

    assert {:ok, %{dates: [%{session: %{public_booking_mode: :hidden}}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, copied.series.id, :personal)

    assert {:ok, details} = Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)

    edits =
      Map.update!(attrs, :sessions, fn [session] ->
        [
          %{
            session
            | starts_at: moment(s, ~T[11:00:00]),
              ends_at: moment(s, ~T[11:45:00]),
              public_booking_mode: :online
          }
        ]
      end)

    assert {:ok, [^id]} =
             Groups.edit(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               s.service.id,
               edits,
               details.revision,
               "personal-edit"
             )

    assert {:ok, updated} = Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)
    assert [%{session: revised}] = updated.dates
    assert revised.starts_at == moment(s, ~T[11:00:00])
    assert revised.public_booking_mode == :hidden

    assert {:ok, [^id]} =
             Groups.delete(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               updated.revision,
               "personal-delete",
               :personal
             )

    assert {:error, :not_found} = Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)
  end

  test "an empty service choice asks for a personal service",
       %{s: s, p: p, base: base} do
    assert {:ok, other} =
             Ritmica.Catalog.create_service(s.owner.id, s.org.id, %{
               name: "Другая персональная услуга",
               category_id: s.service.category_id,
               duration_minutes: 30
             })

    offer(%{s | service: other}, p, s.branch)
    conn = staff_conn(s.owner, "personal-service-required@example.test")
    {:ok, view, _} = live(conn, base <> "/personal-schedule?schedule=1&day=#{s.day}")

    render_submit(element(view, "#group-series-form"), %{})

    assert has_element?(
             view,
             "#group-schedule-error[role=alert]",
             "Выберите персональную услугу."
           )

    refute render(view) =~ "Выберите групповую услугу."
  end

  test "copying a personal series preselects only the same confirmed client on every date",
       %{s: s, p: p, base: base} do
    original = series_attrs(s, p)

    attrs =
      original
      |> Map.put(:customers, [s.customer.id])
      |> Map.update!(:sessions, fn rows ->
        rows ++ [%{starts_at: moment(s, ~T[13:00:00]), performer_id: p.id, capacity: 1}]
      end)

    assert {:ok, [id]} =
             Groups.create(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               attrs,
               "personal-copy-client"
             )

    conn = staff_conn(s.owner, "personal-copy-client@example.test")
    copy_path = base <> "/personal-schedule?schedule=copy&source=#{id}&day=#{s.day}"
    {:ok, copy, _} = live(conn, copy_path)
    assert has_element?(copy, "#group-series-form button[phx-click=customer-remove]")
    assert has_element?(copy, "#group-series-form li", s.customer.name)
    render_click(element(copy, "[phx-click=check-schedule]"))
    assert has_element?(copy, ".series-conflict", "У клиента уже есть запись")
    assert has_element?(copy, ".series-conflict", "Исполнитель занят")

    assert {:ok, [%{series: %{id: ^id}}]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{}, :personal)

    restricted = account("Administrator without booking rights")
    grant(s.owner, s.org, restricted, :admin, [s.branch])

    assert {:ok, :admin} =
             Ritmica.Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"book" => false},
               :any
             )

    restricted_conn = staff_conn(restricted, "personal-copy-restricted@example.test")
    {:ok, restricted_view, _} = live(restricted_conn, copy_path)
    assert has_element?(restricted_view, "#group-create")
    assert has_element?(restricted_view, "#personal-copy-#{id}")
    assert has_element?(restricted_view, "#group-series-form")
    refute has_element?(restricted_view, "#group-series-form button[phx-click=customer-remove]")
    refute has_element?(restricted_view, "#series-customer-query")

    {:ok, restricted_journal, _} =
      live(restricted_conn, base <> "/journal?day=#{s.day}&group_schedule=personal")

    assert has_element?(restricted_journal, "#group-series-form")

    assert {:error, :forbidden} =
             Groups.create(
               restricted.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               attrs,
               "without-book-permission"
             )

    render_click(element(copy, "#group-series-form button[phx-click=customer-remove]"))
    refute has_element?(copy, "#group-series-form button[phx-click=customer-remove]")

    next = Date.add(s.day, 7)

    fields = %{
      "first" => to_string(next),
      "last" => to_string(next)
    }

    select_client(copy, s.customer)
    render_submit(element(copy, "#group-series-form"), fields)

    assert render(copy) =~ "Расписание создано."

    assert {:ok, [created, original]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{}, :personal)

    assert Enum.map(created.guests, & &1.customer_id) == [s.customer.id]
    assert [%{id: booking}, _] = original.guests

    assert {:ok, [_]} =
             Bookings.cancel(
               s.owner.id,
               s.org.id,
               "personal-copy-mixed",
               booking,
               "Клиент отменил"
             )

    {:ok, mixed, _} = live(conn, copy_path)
    refute has_element?(mixed, "#group-series-form button[phx-click=customer-remove]")
  end

  test "journal hides a personal window outside the branch booking horizon",
       %{s: s, p: p, base: base} do
    series = legacy_personal_series(s, series_attrs(s, p))

    assert {:ok, %{dates: [%{session: slot}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, series, :personal)

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               address: "Тестовая улица, 1",
               booking_horizon_days: 1
             })

    add_second_room(s)
    conn = staff_conn(s.owner, "personal-window-horizon@example.test")
    path = base <> "/journal?day=#{s.day}&view=day"
    {:ok, journal, _} = live(conn, path)

    assert has_element?(journal, "#journal-calendar")
    refute has_element?(journal, "#journal-calendar[data-calendar*='personal-window-#{slot.id}']")

    render_patch(journal, path <> "&grouping=spaces")
    assert has_element?(journal, "#journal-calendar[data-calendar*='personal-window-#{slot.id}']")
    {:ok, closed, _} = live(conn, path <> "&new=1&personal_window=#{slot.id}")
    refute has_element?(closed, "#new-booking-sheet")
  end

  test "a fully booked personal series can be extended without copying the client", %{
    s: s,
    p: p,
    base: base
  } do
    id = legacy_personal_series(s, series_attrs(s, p))
    read = fn -> Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal) end
    {:ok, %{dates: [%{session: slot}]}} = read.()

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "booked-personal", s.customer.id, [
               %{branch_id: s.branch.id, session_id: slot.id}
             ])

    conn = staff_conn(s.owner, "extend-personal@example.test")
    {:ok, view, _} = live(conn, base <> "/personal-schedule?day=#{s.day}")
    render_click(element(view, "#personal-edit-#{id}"))
    assert has_element?(view, ".series-editor-heading h2", "Добавить даты")
    assert has_element?(view, ~s(#group-period-start[value="#{Date.add(s.day, 7)}"]))
    render_submit(element(view, "#group-series-form"), %{})
    assert render(view) =~ "Расписание обновлено."
    assert {:ok, %{dates: [%{session: ^slot, seats: 1}, %{session: added, seats: 0}]}} = read.()
    assert added.starts_at == moment(s, ~T[10:00:00], Date.add(s.day, 7))
  end

  test "personal table rows keep editing and access to individual lessons in the list",
       %{s: s, p: p, base: base} do
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:payments])

    attrs =
      Map.update!(
        series_attrs(s, p),
        :sessions,
        &Enum.map(&1, fn row -> Map.put(row, :space_id, s.space_id) end)
      )

    id = legacy_personal_series(s, attrs)

    add_second_room(s)
    conn = staff_conn(s.owner, "personal-cards@example.test")
    {:ok, view, _} = live(conn, base <> "/personal-schedule?day=#{s.day}")

    schedule_row = "tr#personal-schedule-#{id}"
    refute has_element?(view, schedule_row, "Осталось")
    refute has_element?(view, schedule_row, "Занятий:")
    assert has_element?(view, schedule_row, "10:00–10:45")
    assert has_element?(view, schedule_row, "Свободно")
    refute has_element?(view, "#personal-history-#{id}")

    assert has_element?(
             view,
             "#personal-dates-#{id} + #personal-edit-#{id} + #personal-copy-#{id} + #personal-delete-#{id}"
           )

    assert has_element?(view, "#{schedule_row} #personal-edit-#{id}.table-action[title] svg")
    assert has_element?(view, "#{schedule_row} .schedule-staff[data-label=Исполнитель]", p.name)
    assert has_element?(view, schedule_row, "Кабинет")

    assert has_element?(view, "#{schedule_row} .schedule-list-title", s.service.name)
    render_click(element(view, "#personal-series-open-#{id}"))

    assert has_element?(view, "#group-schedule-dialog .schedule-overview", p.name)
    assert has_element?(view, "#group-schedule-dialog .schedule-overview", "Осталось 1 из 1")
    assert has_element?(view, "#group-schedule-dialog .schedule-dates-list li", "10:00–10:45")
    render_click(element(view, "#group-series-tab-settings"))
    assert has_element?(view, "#group-series-edit-dialog #group-series-form[data-admin-editor]")
    refute has_element?(view, "#group-schedule-dialog")

    render_submit(element(view, "#group-series-form"), %{
      "rows" => %{"1" => %{"start" => "11:00", "end" => "11:45"}}
    })

    assert assert_patch(view) =~ "series=#{id}"
    assert has_element?(view, "#group-schedule-dialog .schedule-dates-list li", "11:00–11:45")
    assert has_element?(view, schedule_row, "11:00–11:45")
    refute has_element?(view, "#group-series-edit-dialog")

    assert {:ok, %{dates: [%{session: slot}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)

    journal_path = base <> "/journal?day=#{s.day}"
    {:ok, journal, _} = live(conn, journal_path <> "&view=day")
    refute has_element?(journal, "#open-group-#{slot.id}")

    personal_window_id = "personal-window-#{slot.id}"

    for mode <- ["week", "day"] do
      path = journal_path <> "&view=#{mode}"

      [calendar] =
        journal
        |> render_patch(path)
        |> LazyHTML.from_document()
        |> LazyHTML.query("#journal-calendar")
        |> LazyHTML.attribute("data-calendar")

      assert_patch(journal, path)
      data = Jason.decode!(calendar)
      assert data["events"] == []

      assert %{"display" => "background", "backgroundColor" => "transparent"} =
               Enum.find(data["windows"], &(&1["id"] == personal_window_id))
    end

    render_click(journal, "calendar-open", %{"id" => "personal-window-#{slot.id}"})
    assert assert_patch(journal) =~ "personal_window=#{slot.id}"
    assert has_element?(journal, "#new-booking-sheet input[name='entry[time]'][value='11:00']")

    assert has_element?(
             journal,
             "#new-booking-sheet input[name='entry[service]'][value='#{s.service.id}'][checked]"
           )

    journal
    |> form("#new-journal-entry-form", entry: %{customer_query: s.customer.name})
    |> render_change()

    render_click(element(journal, "button[phx-click=pick]", s.customer.name))
    render_submit(form(journal, "#new-journal-entry-form"))

    assert {:ok, %{dates: [%{guest: %{id: booking_id}, session: %{id: session_id}}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, id, :personal)

    assert session_id == slot.id

    {:ok, list, _} = live(conn, base <> "/personal-schedule?day=#{s.day}")
    assert has_element?(list, "#{schedule_row} #series-client-#{id}", s.customer.name)
    render_click(element(list, "#series-client-#{id}"))
    assert has_element?(list, "#customer-card-title", s.customer.name)
    assert has_element?(list, "#group-title", "Серии персональных занятий")
    refute has_element?(list, "#visit-sheet")
    refute has_element?(list, "#group-schedule-dialog")
    render_click(element(list, "#customer-card [data-group-close]"))
    render_click(element(list, "#series-staff-#{id}-#{p.id}"))
    assert has_element?(list, "#series-staff-card-title", p.name)
    assert has_element?(list, ".series-staff-week [aria-current=date]")
    render_click(element(list, "#series-staff-card [data-group-close]"))
    refute has_element?(list, "#{schedule_row} [data-payment]")
    render_click(element(list, "#personal-series-open-#{id}"))

    assert has_element?(
             list,
             "#group-schedule-dialog[data-return-focus='personal-series-open-#{id}']"
           )

    refute has_element?(list, "#group-series-form")

    assert has_element?(
             list,
             "#group-schedule-dialog #date-client-#{slot.id}",
             s.customer.name
           )

    assert has_element?(list, "#group-schedule-dialog .schedule-dates-list", s.customer.name)

    render_click(element(list, "#group-session-#{slot.id}"))

    assert has_element?(
             list,
             "#schedule-session-drawer[data-return-focus='group-session-#{slot.id}']"
           )

    assert has_element?(list, "#schedule-session-back", "К расписанию")
    assert has_element?(list, "#schedule-edit-date", "Изменить занятие")
    render_click(element(list, "#schedule-edit-date"))
    assert has_element?(list, ~s(#schedule-session-drawer input[name=time][value="11:00"]))
    render_click(element(list, "#schedule-session-drawer [data-group-close]"))
    assert has_element?(list, "#schedule-edit-date")
    refute has_element?(list, "#group-schedule-dialog")
    render_click(element(list, "#schedule-session-drawer [aria-label='Закрыть занятие']"))
    assert has_element?(list, "#group-schedule-dialog #group-session-#{slot.id}")

    render_click(element(list, "#group-session-#{slot.id}"))
    list |> element("#schedule-participant-visit-#{booking_id}") |> render_click()

    return_link =
      "#visit-sheet [data-close-visit][href*='record=#{slot.id}'][href*='series=#{id}']"

    assert has_element?(list, return_link)
    render_click(element(list, "#visit-sheet .saved-client-link"))
    assert has_element?(list, "#customer-card-title", s.customer.name)
    render_click(element(list, "#customer-card .panel-back-arrow"))
    assert has_element?(list, return_link)
    render_click(element(list, "#visit-sheet .work-visit-tabs a", "История"))
    assert has_element?(list, return_link)
    render_click(element(list, "#visit-sheet a", "Редактировать"))
    assert has_element?(list, "#schedule-session-drawer.schedule-session-editor")
    refute has_element?(list, "#schedule-session-drawer input[name=capacity]")

    schedule_form = "#schedule-session-drawer form[phx-submit=save-schedule]"

    assert has_element?(
             list,
             ".schedule-session-footer button[type=submit][form='schedule-session-#{slot.id}-schedule-form']",
             "Сохранить"
           )

    refute has_element?(list, schedule_form <> " button[type=submit]", "Сохранить")

    params = %{"day" => to_string(s.day), "time" => "12:00"}
    list |> form(schedule_form, params) |> render_change()
    refute has_element?(list, "#group-session-notice", "Расписание занятия обновлено.")
    assert has_element?(list, schedule_form <> " input[name=time][value='12:00']")

    list |> form(schedule_form, params) |> render_submit()
    assert has_element?(list, "#group-session-notice", "Расписание занятия обновлено.")
    assert {:ok, moved} = Ritmica.Scheduling.Visit.get(s.owner.id, s.org.id, booking_id)
    assert moved.session_id == slot.id
    assert Calendar.strftime(moved.starts_at, "%H:%M") == "12:00"

    list |> element("#schedule-session-drawer [data-group-close]") |> render_click()
    list |> element(return_link) |> render_click()
    render_click(element(list, "#schedule-session-drawer [aria-label='Закрыть занятие']"))
    assert has_element?(list, "#group-schedule-dialog #group-session-#{slot.id}")

    direct = base <> "/personal-schedule?series=#{id}&day=#{s.day}&focus_session=#{slot.id}"
    {:ok, direct_view, _} = live(conn, direct)
    assert has_element?(direct_view, schedule_row)

    assert has_element?(
             direct_view,
             "#group-schedule-dialog[data-initial-focus='group-session-#{slot.id}']"
           )

    admin = account("Schedule reader")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    assert {:ok, :admin} =
             Ritmica.Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"edit_schedule" => false},
               :any
             )

    {:ok, reader, _} =
      live(
        staff_conn(admin, "personal-card-reader@example.test"),
        base <> "/personal-schedule?day=#{s.day}"
      )

    refute has_element?(reader, "#personal-edit-#{id}")
    render_click(element(reader, "#personal-dates-#{id}"))
    assert has_element?(reader, "#group-schedule-dialog #group-session-#{slot.id}")
    refute has_element?(reader, "#group-series-form")
  end

  defp public_choices(s, p) do
    OrganizationStorage.run(s.org.id, fn ->
      BookingWeek.read(
        s.org.id,
        s.branch.id,
        s.service.id,
        p.id,
        s.day,
        s.day,
        moment(s, ~T[10:00:00])
      )
    end)
  end

  defp series_attrs(s, p) do
    %{
      name: "Персональная серия",
      kind: :personal,
      sessions: [
        %{
          starts_at: moment(s, ~T[10:00:00]),
          ends_at: moment(s, ~T[10:45:00]),
          performer_id: p.id,
          capacity: 1
        }
      ]
    }
  end

  defp legacy_personal_series(s, attrs) do
    {:ok, %{series: %{id: id}}} =
      Scheduling.create_series(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs)

    id
  end

  defp select_client(view, customer) do
    assert has_element?(view, "#group-schedule-options #series-customer-query")

    view
    |> form("#group-series-form", %{"customer_query" => customer.name})
    |> render_change(%{"_target" => ["customer_query"]})

    view
    |> element("#group-series-form button[phx-click=customer-add][phx-value-id='#{customer.id}']")
    |> render_click()
  end
end
