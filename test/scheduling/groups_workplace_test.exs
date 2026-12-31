defmodule Ritmica.GroupsWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  import Ritmica.WorkplaceFixtures,
    only: [capture_workplace_mail: 0, staff_conn: 2, age_workplace_challenges: 1, shift_code: 1]

  alias Ritmica.{Payments, ShiftCancellations}
  alias Ritmica.Payments.Refund

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  for scope <- [:row, :day] do
    @scope scope
    test "copy #{@scope} through the weekly timetable keeps clients in their original session" do
      s = studio("weekly-copy-#{@scope}")
      person = performer(s)
      shift(s, person)
      {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
      Repo.update!(Ecto.Changeset.change(s.service, service_type: "group", capacity: 4))

      %{sessions: [first, _]} =
        series(s, person, [moment(s, ~T[10:00:00]), moment(s, ~T[12:00:00])])

      {:ok, [booking_id]} =
        Ritmica.Bookings.book(s.owner.id, s.org.id, "source", s.customer.id, [
          %{branch_id: s.branch.id, session_id: first.id}
        ])

      target = Date.add(s.day, 7)
      path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/groups?day=#{s.day}"
      conn = staff_conn(s.owner, "weekly-#{@scope}@example.test")
      {:ok, view, _} = live(conn, path)
      trigger = if @scope == :row, do: "#copy-row-#{first.id}", else: "#copy-day-#{s.day}"
      render_click(element(view, trigger))

      count =
        if @scope == :row do
          for day <- [target, Date.add(target, 14)] do
            render_change(form(view, "#group-copy form"), %{
              "selection" => "dates",
              "date" => to_string(day)
            })

            render_click(element(view, "#group-copy [phx-click=add-date]"))
          end

          render_submit(form(view, "#group-copy form"), %{"selection" => "dates"})
          2
        else
          render_submit(form(view, "#group-copy form"), %{
            "first" => to_string(target),
            "last" => to_string(target),
            "weekdays" => [to_string(Date.day_of_week(target))]
          })

          2
        end

      assert render(view) =~ "Занятий к созданию: #{count}"
      render_click(element(view, "#group-copy [phx-click=confirm]"))
      assert Repo.aggregate(Ritmica.Scheduling.Session, :count) == count + 2
      assert Repo.aggregate(Ritmica.Scheduling.Booking, :count) == 1
      assert Repo.get!(Ritmica.Scheduling.Booking, booking_id).session_id == first.id
    end
  end

  test "rolling back the navigation keeps the original date editor and honors saved closures" do
    previous = Application.fetch_env!(:ritmica, :journal_windows_ui)
    Application.put_env(:ritmica, :journal_windows_ui, false)
    on_exit(fn -> Application.put_env(:ritmica, :journal_windows_ui, previous) end)
    s = studio("windows-ui-rollback")
    p = performer(s)
    shift(s, p)
    public!(s)

    {:ok, _} =
      Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes, :online_booking])

    row = %{
      kind: :closed,
      performer_id: p.id,
      service_ids: nil,
      starts_at: moment(s, ~T[08:00:00]),
      ends_at: moment(s, ~T[20:00:00])
    }

    {:ok, plan} = Ritmica.Scheduling.Windows.preview(s.owner.id, s.org.id, s.branch.id, [row])

    {:ok, [_]} =
      Ritmica.Scheduling.Windows.apply(s.owner.id, s.org.id, s.branch.id, [row], plan, "rollback")

    conn = staff_conn(s.owner, "windows-rollback@example.test")
    base = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}"
    {:ok, grid, _} = live(conn, base <> "/journal?mode=windows&day=#{s.day}")
    refute has_element?(grid, "#window-open")
    {:ok, groups, _} = live(conn, base <> "/groups?create=1&day=#{s.day}")
    assert has_element?(groups, "#group-dates")

    assert {:ok, %{slots: []}} =
             Ritmica.Scheduling.public_availability(s.org.slug, s.branch.id, s.service.id, s.day)
  end

  test "group dates open the same card from series and journal; adding and replacement keep the other dates" do
    s = studio("stage05-series")
    trainer = performer(s)
    substitute = performer(s, "Substitute")
    shift(s, trainer)
    shift(s, substitute)
    assert {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
    conn = staff_conn(s.owner, "series-stage05@example.test")
    groups = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/groups"

    assert {:ok, view, _} = live(conn, "#{groups}?day=#{s.day}")
    assert has_element?(view, ".work-empty.ritmica-empty", "На эту неделю занятий нет.")

    for label <- ["Услуги", "Категории", "Групповые занятия"] do
      assert has_element?(view, "#branch-service-tabs a", label)
    end

    assert has_element?(
             view,
             "header #branch-service-tabs a[aria-current=page]",
             "Групповые занятия"
           )

    refute has_element?(view, "#work-sidebar-nav", "Курсы и серии")
    assert has_element?(view, ".work-toolbar > #group-create", "Создать занятие")
    refute has_element?(view, ".admin-page-heading #group-create")

    assert {:error, {:live_redirect, %{to: windows}}} =
             render_click(element(view, "#group-create"))

    assert windows =~ "mode=windows"
    assert {:ok, editor, _} = live(conn, windows)
    assert has_element?(editor, "#window-editor")

    %{series: series, sessions: [first, second]} =
      series(s, trainer, [moment(s, ~T[10:00:00]), moment(s, ~T[10:00:00], Date.add(s.day, 7))])

    assert {:ok, view, _} = live(conn, "#{groups}?series=#{series.id}&day=#{s.day}")
    assert has_element?(view, "#weekly-group-rows")
    assert has_element?(view, "#group-schedule-dialog .schedule-dates-list")
    assert has_element?(view, "#group-series-open-#{series.id}")
    render_change(element(view, "#series-date-rows form"), %{"sort" => "latest"})
    assert has_element?(view, ".schedule-dates-list li:first-child #group-session-#{second.id}")
    render_click(element(view, "#group-series-tab-notes"))
    assert assert_patch(view) =~ "series_section=notes"

    assert render_submit(element(view, "#series-note"), %{"body" => "Проверка серии"}) =~
             "Проверка серии"

    render_click(element(view, "#group-series-tab-history"))
    assert assert_patch(view) =~ "series_section=history"
    assert has_element?(view, "#group-series-tab-history[aria-current=page]")
    assert has_element?(view, ".schedule-history", "Занятие создано")
    refute has_element?(view, ".schedule-dates-list")
    render_click(element(view, "#group-series-tab-add"))
    assert assert_patch(view) =~ "series_section=add"
    assert has_element?(view, "a[href*='group_series=#{series.id}']", "Добавить даты в окнах")

    assert {:ok, [_]} =
             Ritmica.Scheduling.Groups.add(
               s.owner.id,
               s.org.id,
               series.id,
               [
                 %{
                   starts_at: moment(s, ~T[10:00:00], Date.add(s.day, 14)),
                   performer_id: trainer.id,
                   capacity: 2
                 }
               ],
               "series-extra"
             )

    assert length(Repo.all(Ritmica.Scheduling.Session)) == 3

    render_click(element(view, "#group-series-tab-replace"))
    assert assert_patch(view) =~ "series_section=replace"

    assert view
           |> form("#group-replacement", %{
             "session" => to_string(first.id),
             "scope" => "one",
             "trainer" => to_string(substitute.id)
           })
           |> render_submit() =~ "Новый исполнитель"

    assert render_click(element(view, "[phx-click=replace-confirm]")) =~ "Исполнитель заменён"
    assert Repo.reload!(first).performer_id == substitute.id
    assert Repo.reload!(second).performer_id == trainer.id

    render_click(element(view, "#group-series-tab-dates"))
    assert assert_patch(view) =~ "series_section=dates"
    assert render_click(element(view, "#group-session-#{first.id}")) =~ "Занято 0 / 2"
    card_path = assert_patch(view)
    assert card_path =~ "record=#{first.id}"
    assert has_element?(view, "#schedule-session-drawer")
    refute has_element?(view, "#group-schedule-dialog")
    render_click(element(view, "#schedule-session-tab-history"))
    assert assert_patch(view) =~ "record_tab=history"
    assert has_element?(view, ".schedule-history [data-subject='#{first.id}']")
    refute has_element?(view, ".schedule-history [data-subject='#{second.id}']")

    journal =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}&view=list"

    assert {:ok, calendar, _} = live(conn, journal)
    assert has_element?(calendar, "#open-group-#{first.id}")

    from_calendar = render_click(calendar, "calendar-open", %{"id" => "group-#{first.id}"})
    from_journal = assert_patch(calendar)
    assert from_journal =~ "/journal?"
    assert from_journal =~ "record=#{first.id}"
    assert from_journal =~ "view=list"
    assert from_calendar =~ "Занято 0 / 2"
    assert from_calendar =~ "Substitute"
    assert has_element?(calendar, "#schedule-session-drawer")
    refute has_element?(calendar, "#schedule-session-drawer .schedule-overview", "Онлайн-запись")
    assert render_click(element(calendar, "#schedule-add-client")) =~ "Поиск клиента"
    calendar |> form("#group-participant-search", %{"q" => s.customer.name}) |> render_change()
    render_click(element(calendar, "#group-customer-#{s.customer.id}"))
    assert calendar |> form("#group-participant-book") |> render_submit() =~ "Занято 1 / 2"
    render_click(element(calendar, "#client-open-#{s.customer.id}"))
    client_path = assert_patch(calendar)
    assert client_path =~ "/journal?"
    assert client_path =~ "view=list"
    assert has_element?(calendar, "#work-journal")
    assert has_element?(calendar, "#customer-card", s.customer.name)
    refute has_element?(calendar, "#schedule-session-drawer")
    render_click(element(calendar, "#customer-card [title='К записи']"))
    visit_path = assert_patch(calendar)
    assert visit_path =~ "record_kind=visit"
    render_click(element(calendar, "#visit-sheet .saved-client-link"))
    assert assert_patch(calendar) != client_path

    assert has_element?(
             calendar,
             "#customer-card .schedule-drawer-back[aria-label='Назад к визиту']"
           )

    render_click(element(calendar, "#customer-card .schedule-drawer-back"))

    assert URI.decode_query(URI.parse(assert_patch(calendar)).query) ==
             URI.decode_query(URI.parse(visit_path).query)

    assert has_element?(
             calendar,
             "#visit-sheet .schedule-drawer-back[aria-label='Назад к клиенту']"
           )

    render_click(element(calendar, "#visit-sheet .schedule-drawer-back"))
    assert_patch(calendar, client_path)
    render_click(element(calendar, "#customer-card .schedule-drawer-back"))
    assert_patch(calendar, from_journal)
    assert has_element?(calendar, "#schedule-session-drawer")
    render_click(element(calendar, "#schedule-session-drawer [data-group-close]"))
    assert_patch(calendar, journal)
    refute has_element?(calendar, "#schedule-session-drawer")
    assert has_element?(calendar, ".work-journal-results .work-badge", "1 / 2 мест")

    outsider = studio("stage05-other")
    outsider_conn = staff_conn(outsider.owner, "other-stage05@example.test")
    assert {:ok, direct, _} = live(conn, visit_path)
    assert has_element?(direct, "#visit-sheet")
    assert {:ok, denied_visit, _} = live(outsider_conn, visit_path)
    refute has_element?(denied_visit, "#visit-sheet")
    refute render(denied_visit) =~ s.customer.name
    assert {:ok, denied_panel, _} = live(outsider_conn, client_path)
    refute has_element?(denied_panel, "#customer-card")
    assert {:ok, _, denied} = live(outsider_conn, card_path)
    assert denied =~ "Занятия недоступны"
    refute denied =~ "Substitute"
  end

  test "group attendance and notes stay with one participant and cancelling a date preserves the series" do
    s = studio("stage05-participants")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, _} =
             Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [
               :group_classes,
               :payments,
               :advertising
             ])

    moments = for day <- [s.day, Date.add(s.day, 7)], do: moment(s, ~T[10:00:00], day)
    %{sessions: [first, next]} = series(s, trainer, moments)

    {:ok, second} =
      Ritmica.Customers.create(s.owner.id, s.org.id, s.branch.id, %{
        name: "Second",
        phone: "+79991234578"
      })

    selection = fn session -> %{branch_id: s.branch.id, session_id: session.id} end

    {:ok, [a, other]} =
      Ritmica.Bookings.book(s.owner.id, s.org.id, "class-a", s.customer.id, [
        selection.(first),
        selection.(next)
      ])

    assert {:ok, payment} = Payments.charge(s.owner.id, s.org.id, "class-cash", [a], :cash)

    email = "participants-stage05@example.test"
    conn = staff_conn(s.owner, email)
    groups = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/groups"
    card = "#{groups}?day=#{s.day}&session=#{first.id}"
    assert {:ok, view, _} = live(conn, card)

    render_click(element(view, "#schedule-add-client"))

    assert view |> form("[phx-change=participant-search]", %{"q" => "Second"}) |> render_change() =~
             "Second"

    render_click(element(view, "#group-customer-#{second.id}"))
    assert view |> form("#group-participant-book") |> render_submit() =~ "Занято 2 / 2"

    alias Ritmica.Scheduling.Booking
    b = Repo.get_by!(Booking, customer_id: second.id)

    assert has_element?(
             view,
             "#group-participant-#{a} .schedule-person-status",
             "Оплачено · Наличными"
           )

    assert has_element?(view, "#group-participant-#{b.id} .schedule-person-status", "Не оплачено")
    render_click(element(view, "#group-participant-#{a} [phx-click=toggle-attendance-editor]"))

    assert view |> form("#group-attendance-#{a}", %{"state" => "acknowledged"}) |> render_submit() =~
             "Подтвердил"

    assert Repo.get!(Booking, a).attendance == :acknowledged
    assert Repo.reload!(b).attendance == :waiting

    assert {:error, {:live_redirect, %{to: visit_path}}} =
             render_click(element(view, "#schedule-participant-visit-#{a}"))

    # Compare the same paid booking across all four return adapters.
    origin = "/panel/companies/#{s.org.id}"
    visit_base = origin <> "/visits/#{a}"

    snapshots =
      for {path, back} <- [
            {visit_path, card},
            {visit_base <> "?day=#{s.day}", "/locations/#{s.branch.id}/journal?"},
            {visit_base <> "?from_client=#{s.customer.id}", "/operations/clients?"},
            {visit_base <> "?from_conversion=1&conversion_branch=#{s.branch.id}",
             "/network/advertising/conversions?"}
          ] do
        {:ok, drawer, html} = live(conn, path)

        assert has_element?(
                 drawer,
                 "#visit-sheet.schedule-record-drawer .ritmica-dialog-close[href*='#{back}']"
               )

        assert has_element?(drawer, "#schedule-payment-#{a}")
        assert has_element?(drawer, "#visit-sheet [data-save-comment]")
        doc = LazyHTML.from_document(html)

        for selector <- [
              "#visit-title",
              ".schedule-visit-summary",
              "#visit-sheet .detail-tabs",
              "#visit-actions-#{a}"
            ] do
          text = doc |> LazyHTML.query(selector) |> LazyHTML.text() |> String.trim()
          refute text == ""
          text
        end
      end

    assert length(Enum.uniq(snapshots)) == 1

    assert {:ok, visit, _} = live(conn, visit_path)

    render_click(element(visit, ".work-visit-tabs a", "Заметки"))

    assert visit
           |> form("#visit-notes-#{a}-form", body: "Нужен коврик")
           |> render_submit() =~ "Нужен коврик"

    assert {:ok, []} = Ritmica.Notes.booking_notes(s.owner.id, s.org.id, b.id)
    assert {:ok, [%{body: "Нужен коврик"}]} = Ritmica.Notes.booking_notes(s.owner.id, s.org.id, a)

    assert {:error, {:live_redirect, %{to: ^card}}} =
             render_click(
               element(visit, "#visit-sheet [data-close-visit][aria-label='Закрыть визит']")
             )

    assert {:ok, view, _} = live(conn, card)

    refute has_element?(view, "#group-cancel-preview")
    render_click(element(view, "#schedule-action-cancel[aria-haspopup=dialog]"))
    assert has_element?(view, "dialog#group-cancel-dialog textarea#group-cancel-reason[required]")
    render_click(element(view, "#group-cancel-dialog [data-group-close]"))
    refute has_element?(view, "#group-cancel-dialog")
    render_click(element(view, "#schedule-action-cancel"))

    assert view
           |> form("#group-cancel-preview", %{"reason" => "Студия закрыта"})
           |> render_submit() =~
             "Участников к отмене 2"

    assert preview_path = assert_patch(view)
    assert has_element?(view, "dialog#group-cancel-dialog #group-cancel-code")
    refute has_element?(view, "#group-cancel-preview")
    assert preview_path =~ "operation="

    %{"operation" => operation} =
      preview_path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    wrong_path = "#{groups}?day=#{s.day}&session=#{next.id}&operation=#{operation}"
    assert {:ok, wrong, _} = live(conn, wrong_path)
    refute has_element?(wrong, "#group-cancel-code")

    age_workplace_challenges(s.owner.id)
    assert render_click(element(view, "#group-cancel-code")) =~ "Код отправлен"

    assert view
           |> form("#group-cancel-confirm", %{"code" => shift_code(email)})
           |> render_submit() =~ "Отмена выполняется"

    preview = Repo.get!(Ritmica.Payments.ShiftCancellation, operation)

    assert {:ok, %{id: id}} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, preview.id, preview.digest, nil)

    assert id == preview.id
    job = %Oban.Job{args: %{"kind" => "shift", "id" => id, "organization_id" => s.org.id}}
    assert :ok = Payments.Worker.perform(job)
    assert :ok = Payments.Worker.perform(job)
    attempt = Repo.get_by!(Payments.Attempt, reference: payment.payment_reference)
    assert [%{status: :succeeded}] = Repo.all_by(Refund, attempt_id: attempt.id)

    assert {:ok, _, reopened} = live(conn, card)
    assert reopened =~ "Отмена завершена"
    assert reopened =~ "Деньги возвращены · Наличными"
    assert Repo.get!(Booking, a).status == :cancelled
    assert Repo.reload!(b).status == :cancelled
    assert Repo.get!(Booking, other).status == :confirmed
    assert Repo.reload!(first).cancelled_at
    refute Repo.reload!(next).cancelled_at
  end

  test "a group shows the real attendance and benefit payments within the staff member's access" do
    alias Ritmica.{Bookings, Certificates, Organizations, Passes}
    alias Ritmica.Customers
    alias Ritmica.Scheduling.Booking

    s = studio("session-payment-access")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, s.org.id, [
               :group_classes,
               :passes_and_gift_cards
             ])

    %{sessions: [session]} = series(s, trainer, [moment(s, ~T[10:00:00])], 4)
    selection = %{branch_id: s.branch.id, session_id: session.id}
    actor = s.owner.id
    org = s.org.id

    {:ok, pass} = Passes.issue(actor, org, "issue-pass", s.customer.id, %{visits: 1})

    {:ok, [paid]} =
      Bookings.book_with_pass(actor, org, "reserve-pass", s.customer.id, [selection], pass.id)

    [certificate_customer, absent_customer, held_customer] =
      for {name, digits} <- [{"Certificate", 68}, {"Absent", 69}, {"Held", 70}] do
        {:ok, customer} =
          Customers.create(actor, org, s.branch.id, %{name: name, phone: "+799912345#{digits}"})

        customer
      end

    {:ok, [partial]} =
      Bookings.book(actor, org, "book-certificate", certificate_customer.id, [selection])

    {:ok, [absent]} = Bookings.book(actor, org, "book-absent", absent_customer.id, [selection])
    {:ok, [held]} = Bookings.book(actor, org, "book-held", held_customer.id, [selection])

    {:ok, cert} =
      Certificates.issue(actor, org, "issue-cert", certificate_customer.id, 100_000, "RUB", %{
        expires_on: s.day,
        partial: true,
        combine: true
      })

    assert {:ok, _} = Certificates.redeem(actor, org, "partial-cert", cert.id, partial, 50_000)

    Repo.update!(Ecto.Changeset.change(Repo.get!(Booking, paid), status: :completed))
    Repo.update!(Ecto.Changeset.change(Repo.get!(Booking, absent), status: :no_show))
    Repo.update!(Ecto.Changeset.change(Repo.get!(Booking, held), payment_hold: true))

    path =
      "/panel/companies/#{org}/locations/#{s.branch.id}/groups?day=#{s.day}&session=#{session.id}"

    conn = staff_conn(s.owner, "session-payment-access@example.test")
    {:ok, view, _} = live(conn, path)

    assert has_element?(
             view,
             "#group-participant-#{paid} [data-status=arrived]",
             "Визит засчитан"
           )

    assert has_element?(
             view,
             "#group-participant-#{paid} .schedule-person-status",
             "Оплачено · Абонемент"
           )

    assert has_element?(
             view,
             "#group-participant-#{partial} .schedule-person-status",
             "Оплачено частично · Сертификат"
           )

    assert has_element?(view, "#group-participant-#{absent} [data-status=no_show]", "Неявка")

    refute has_element?(
             view,
             "#group-participant-#{absent} .schedule-person-status",
             "Не оплачено"
           )

    for item <- [session, Repo.get!(Booking, paid), Repo.get!(Booking, partial)] do
      Repo.update!(
        Ecto.Changeset.change(item,
          starts_at: DateTime.add(item.starts_at, -10, :day),
          ends_at: DateTime.add(item.ends_at, -10, :day)
        )
      )
    end

    path = String.replace(path, to_string(s.day), to_string(Date.add(s.day, -10)))

    {:ok, view, _} = live(conn, path)

    assert has_element?(
             view,
             "#group-participant-#{paid} [data-status=arrived]",
             "Визит засчитан"
           )

    refute has_element?(view, "#group-close-attendance")
    assert render(view) =~ "Занятие прошло"

    for id <- [partial, paid] do
      action = "#group-participant-#{id} [phx-value-attendance]"

      assert has_element?(
               view,
               "#group-participant-#{id} [data-status=arrived]",
               "Визит засчитан"
             )

      assert has_element?(view, action, "Отметить неявку")
      render_click(element(view, action))
      assert has_element?(view, "#group-participant-#{id} [data-status=absent]", "Неявка")
      assert has_element?(view, action, "Отменить неявку")
      render_click(element(view, action))
      assert has_element?(view, "#group-participant-#{id} [data-status=arrived]")
    end

    assert Repo.get!(Booking, partial).status == :confirmed
    assert Repo.get!(Booking, paid).status == :completed

    desk = account("Reception")
    grant(s.owner, s.org, desk, :reception, [s.branch])
    {:ok, view, _} = live(staff_conn(desk, "group-restricted@example.test"), path)
    refute has_element?(view, "#group-participant-#{paid} .schedule-person-status", "Абонемент")

    refute has_element?(
             view,
             "#group-participant-#{partial} .schedule-person-status",
             "Сертификат"
           )

    assert has_element?(
             view,
             "#group-participant-#{held} [data-status=payment_hold]",
             "Ожидает оплаты"
           )
  end

  test "the session card offers inline registration and saves a new client with their booking" do
    s = studio("session-new-client")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, _} =
             Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes, :payments])

    %{sessions: [session]} = series(s, trainer, [moment(s, ~T[10:00:00])])

    conn = staff_conn(s.owner, "session-new-client@example.test")

    path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}&view=list"

    {:ok, view, _} = live(conn, path)
    assert render_click(view, "calendar-open", %{"id" => "group-#{session.id}"}) =~ "Занято 0 / 2"
    render_click(element(view, "#schedule-add-client"))

    render_change(form(view, "#group-participant-search", %{"q" => "9991234567"}))
    assert has_element?(view, "#group-customer-#{s.customer.id}")
    render_click(element(view, "#group-participant-matches-create"))
    assert has_element?(view, "#group-new-client-phone[value='9991234567']")

    render_submit(
      form(view, "#group-participant-new", %{
        "client" => %{"first_name" => "Другой", "phone" => "8 (999) 123-45-67"}
      })
    )

    assert has_element?(view, "ritmica-toast", "Клиент с таким номером уже существует.")
    assert has_element?(view, "#group-new-client-first-name[value='Другой']")
    assert has_element?(view, "#group-seat-count", "Занято 0 / 2")
    render_click(element(view, "#group-participant-new [phx-click=participant-new-back]"))

    phone = "8 (999) 123-45-86"
    render_change(form(view, "#group-participant-search", %{"q" => phone}))
    assert has_element?(view, "#group-participant-matches", "Клиент не найден")
    render_click(element(view, "#group-participant-matches-create"))
    assert has_element?(view, ~s(#group-new-client-phone[value="#{phone}"]))
    assert has_element?(view, "#group-new-client-first-name")
    assert has_element?(view, "#group-new-client-last-name")
    assert has_element?(view, "#group-new-client-email")

    client = %{"first_name" => "Анна", "last_name" => "Лукина", "email" => "anna@example.test"}

    assert view
           |> form("#group-participant-new", %{"client" => Map.put(client, "phone", "123")})
           |> render_submit() =~ "Введите корректный номер телефона"

    refute Repo.get_by(Ritmica.Customers.Customer, contact_email: client["email"])

    assert view
           |> form("#group-participant-new", %{"client" => Map.put(client, "phone", phone)})
           |> render_submit() =~ "Занято 1 / 2"

    guest = Repo.get_by!(Ritmica.Customers.Customer, contact_email: client["email"])
    assert guest.name == "Анна Лукина"
    assert guest.phone == "+79991234586"

    booking =
      Repo.get_by!(Ritmica.Scheduling.Booking, customer_id: guest.id, session_id: session.id)

    assert has_element?(
             view,
             "#group-participant-#{booking.id} .schedule-person-status",
             "Не оплачено"
           )

    assert has_element?(
             view,
             "#group-participant-#{booking.id} .schedule-person-status",
             "Ожидается"
           )

    assert has_element?(view, "button[popovertarget='participant-actions-#{booking.id}']")

    assert has_element?(
             view,
             "#participant-actions-#{booking.id}[popover] #group-cancel-participant-#{booking.id}[data-confirm]"
           )

    assert render_click(element(view, "#group-cancel-participant-#{booking.id}")) =~
             "Занято 0 / 2"

    assert Repo.reload!(booking).status == :cancelled

    refute has_element?(view, "#schedule-action-note")
    render_click(element(view, "#schedule-session-tab-notes"))
    assert has_element?(view, ".note-start", "Заметок пока нет.")
    refute has_element?(view, "#group-session-note")
    render_click(element(view, "#group-session-note-add"))
    assert has_element?(view, "#group-session-note textarea")
    render_click(element(view, "#group-session-note [phx-click=cancel]"))
    refute has_element?(view, "#group-session-note")
    render_click(element(view, "#group-session-note-add"))

    assert view
           |> form("#group-session-note", %{"body" => "Подготовить коврики"})
           |> render_submit() =~ "Подготовить коврики"

    assert has_element?(view, "#schedule-session-tab-notes[aria-current=page]")
    assert has_element?(view, ".entity-notes article", "Подготовить коврики")
    refute has_element?(view, "#group-session-note")
    assert has_element?(view, "#group-session-note-add")

    render_click(element(view, ".entity-notes article [phx-click=edit]"))
    assert has_element?(view, "#group-session-note textarea", "Подготовить коврики")
    refute has_element?(view, "#group-session-note-add")
    render_click(element(view, "#group-session-note [phx-click=cancel]"))
    assert has_element?(view, "#group-session-note-add")
  end

  test "registering a new participant rolls back the client if the session requires a pass" do
    s = studio("session-register-rollback")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, _} =
             Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [
               :group_classes,
               :passes_and_gift_cards
             ])

    Repo.update!(Ecto.Changeset.change(s.service, active_pass_only: true))
    %{sessions: [session]} = series(s, trainer, [moment(s, ~T[10:00:00])])

    conn = staff_conn(s.owner, "session-register-rollback@example.test")

    path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/groups?day=#{s.day}&session=#{session.id}"

    {:ok, view, _} = live(conn, path)
    render_click(element(view, "#schedule-add-client"))
    render_change(form(view, "#group-participant-search", %{"q" => "Someone new"}))
    render_click(element(view, "#group-participant-matches-create"))
    assert has_element?(view, ~s(#group-new-client-first-name[value="Someone"]))
    assert has_element?(view, ~s(#group-new-client-last-name[value="new"]))

    assert view
           |> form("#group-participant-new", %{"client" => %{"phone" => "+79991234586"}})
           |> render_submit() =~ "нужен действующий абонемент"

    refute Repo.get_by(Ritmica.Customers.Customer, phone: "+79991234586")
    assert has_element?(view, "#group-participant-new")
    assert has_element?(view, "#group-seat-count", "Занято 0 / 2")
  end

  test "a group cancellation preview is stale after the same session is revised" do
    s = studio("class-preview-revision")
    trainer = performer(s)
    shift(s, trainer)
    assert {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
    %{sessions: [session]} = series(s, trainer, [moment(s, ~T[10:00:00])])

    assert {:ok, before} =
             ShiftCancellations.preview_session(s.owner.id, s.org.id, session.id, "Занятие снято")

    session |> Ecto.Changeset.change(capacity: 3) |> Repo.update!()

    assert {:error, :stale_preview} =
             ShiftCancellations.confirm(s.owner.id, s.org.id, before.id, before.digest, nil)

    assert {:ok, after_change} =
             ShiftCancellations.preview_session(s.owner.id, s.org.id, session.id, "Занятие снято")

    assert before.session_id == after_change.session_id
    refute before.digest == after_change.digest
    refute Repo.reload!(session).cancelled_at
  end
end
