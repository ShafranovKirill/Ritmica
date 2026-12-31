defmodule Ritmica.JournalLiveTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.Workplace

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "the date picker offers Today only outside the displayed day or week" do
    s = studio("journal-today-navigation")
    trainer = performer(s)
    shift(s, trainer)
    conn = staff_conn(s.owner, "today-navigation@example.test")
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"
    today = DateTime.now!(s.branch.time_zone) |> DateTime.to_date()

    for {query, label} <- [
          {"view=day", "Следующий день"},
          {"view=week&staff=#{trainer.id}", "Следующая неделя"}
        ] do
      {:ok, view, _} = live(conn, path <> "?day=#{today}&#{query}")
      refute has_element?(view, "[data-journal-today]")
      render_click(element(view, ".schedule-date-picker [aria-label='#{label}']"))
      assert has_element?(view, "[data-journal-today]", "Сегодня")
      render_click(element(view, "[data-journal-today]"))
      assert has_element?(view, "#journal-date-calendar ritmica-calendar[data-day='#{today}']")
      refute has_element?(view, "[data-journal-today]")
    end
  end

  test "branch switches keep the local day and mode but drop branch filters" do
    s = studio("journal-branch-context")
    shift(s, performer(s))
    other = add_branch(s)
    conn = staff_conn(s.owner, "branch-context@example.test")
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"

    {:ok, view, _} =
      live(
        conn,
        path <> "?day=#{s.day}&view=week&mode=windows&window_service=#{s.service.id}&scale=5"
      )

    target =
      "/panel/companies/#{s.org.id}/locations/#{other.id}/journal?day=#{s.day}&mode=windows&view=day"

    assert has_element?(view, "a[data-workspace-option='#{other.id}'][href='#{target}']")
    refute has_element?(view, "#work-journal[data-journal-scroll]")
    assert_journal_mode(view, "Окна")
    view |> element(".journal-mode:not([aria-current])") |> render_click()
    assert_patch(view)
    assert_journal_mode(view, "Записи")
    view |> element(".journal-mode:not([aria-current])") |> render_click()
    assert_patch(view)
    assert_journal_mode(view, "Окна")
    assert has_element?(view, "#window-service-filter input[value='#{s.service.id}'][checked]")
    render_patch(view, path <> "?day=#{s.day}&window_service=99999999")
    assert has_element?(view, "#journal-new-booking")
    refute has_element?(view, ".journal-mode[href*=window_service]")
  end

  test "an off-shift visit stays in the calendar and list without a separate summary" do
    s = provisioned_studio("journal-grid-without-summary")
    profile = Repo.get!(Ritmica.Organizations.OwnerSetup, s.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
    )

    staff = performer(s)
    shift(s, staff, %{starts_at: ~T[13:00:00], ends_at: ~T[17:00:00]})

    spec = %{
      performer_id: staff.id,
      starts_at: moment(s, ~T[10:00:00]),
      ends_at: moment(s, ~T[10:30:00])
    }

    assert {:ok, [session_id]} =
             Ritmica.Scheduling.Groups.create_work_schedule_entry(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               spec,
               s.customer.id,
               :later,
               "journal-outside-shift"
             )

    {:ok, booking} =
      Ritmica.Access.run(s.owner.id, s.org.id, :journal, fn _ ->
        {:ok, Repo.get_by!(Ritmica.Scheduling.Booking, session_id: session_id)}
      end)

    booking_id = to_string(booking.id)
    conn = staff_conn(s.owner, "journal-grid-without-summary@example.test")
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"

    {:ok, view, _} = live(conn, path)

    for mode <- ["day", "week"] do
      html = render_patch(view, path <> "&view=#{mode}")
      assert has_element?(view, "#work-journal[data-journal-scroll] #journal-calendar")

      assert has_element?(
               view,
               "#journal-calendar.work-client-region ritmica-loading-watch .work-skeleton-calendar[role=status]"
             )

      assert has_element?(view, ".work-journal-results[data-has-rows]")
      refute has_element?(view, "#schedule-summary")

      [calendar] =
        html
        |> LazyHTML.from_document()
        |> LazyHTML.query("#journal-calendar")
        |> LazyHTML.attribute("data-calendar")

      assert [%{"id" => ^booking_id}] = Jason.decode!(calendar)["events"]
    end

    render_patch(view, path <> "&view=list")
    assert has_element?(view, "#work-journal[data-journal-scroll] #journal-calendar")
    refute has_element?(view, "#schedule-summary")
    view |> element(".work-journal-results #open-visit-#{booking_id}") |> render_click()
    assert_patch(view)
    assert has_element?(view, "#visit-sheet")
  end

  test "window filters combine available starts for the chosen services" do
    s = studio("window-service-filters")
    staff = performer(s)
    shift(s, staff)

    [second, third] =
      for name <- ["Yoga", "Stretching"] do
        {:ok, service} =
          Ritmica.Catalog.create_service(s.owner.id, s.org.id, %{
            name: name,
            category_id: s.service.category_id,
            duration_minutes: 30
          })

        offer(%{s | service: service}, staff, s.branch)
        service
      end

    conn = staff_conn(s.owner, "window-service-filters@example.test")

    path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?mode=windows&day=#{s.day}&window_service=#{s.service.id}"

    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#window-service-filter input[value='#{s.service.id}'][checked]")

    view
    |> form("#window-service-filter form")
    |> render_submit(%{"ids" => [to_string(s.service.id), to_string(second.id)]})

    assert_patch(view)
    assert has_element?(view, ".window-starts span", s.service.name)
    assert has_element?(view, ".window-starts span", second.name)
    refute has_element?(view, ".window-starts span", third.name)
  end

  test "selected calendar intervals stay visible and save only the chosen service" do
    s = studio("selected-windows")
    person = performer(s)
    conn = staff_conn(s.owner, "selected-windows@example.test")

    path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?mode=windows&day=#{s.day}"

    {:ok, view, _} = live(conn, path)
    view |> element("#window-create-menu [phx-click=window-select]") |> render_click()
    slot = %{"starts" => "#{s.day}T09:00:00", "staff_id" => to_string(person.id)}
    render_click(view, "calendar-new", slot)
    render_click(view, "calendar-new", %{slot | "starts" => "#{s.day}T13:00:00"})

    selection = fn ->
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#journal-calendar")
      |> LazyHTML.attribute("data-calendar")
      |> List.first()
      |> Jason.decode!()
      |> Map.fetch!("selectedWindows")
    end

    assert length(selection.()) == 2
    render_click(view, "calendar-new", slot)
    assert [%{"starts" => remaining}] = selection.()
    assert remaining == "#{s.day}T13:00:00"

    view |> element("#window-batch-trigger") |> render_click()
    assert has_element?(view, "#window-editor .window-editor-intervals li", "13:00")
    refute has_element?(view, "#window-editor [name='w[kind]']")

    view
    |> element("#window-editor form")
    |> render_submit(%{"w" => %{"service" => to_string(s.service.id)}})

    view |> element("#window-editor [phx-click=apply]") |> render_click()

    assert {:ok, [%{kind: :open, service_ids: ids}]} =
             Ritmica.Scheduling.Windows.list(
               s.owner.id,
               s.org.id,
               s.branch.id,
               Date.range(s.day, s.day),
               [person.id]
             )

    assert ids == [s.service.id]
    assert selection.() == []
    assert has_element?(view, ".journal-save-result", "Сохранено окон: 1")

    assert [%{"start" => start, "extendedProps" => %{"manualLabel" => label}}] =
             view
             |> render()
             |> LazyHTML.from_document()
             |> LazyHTML.query("#journal-calendar")
             |> LazyHTML.attribute("data-calendar")
             |> hd()
             |> Jason.decode!()
             |> Map.fetch!("manualWindows")

    assert start == "#{s.day}T13:00:00Z"
    assert label == s.service.name

    # Reopen the saved interval from another day and apply the same rule again.
    render_patch(view, String.replace(path, to_string(s.day), to_string(Date.add(s.day, -1))))
    render_click(view, "calendar-new", %{slot | "starts" => remaining})

    view
    |> element("#window-editor form")
    |> render_submit(%{"w" => %{"service" => to_string(s.service.id)}})

    assert has_element?(view, ".window-review-status", "Уже открыто")
    view |> element("#window-editor [phx-click=apply]") |> render_click()
    assert has_element?(view, ".journal-save-result", "Это время уже открыто")
    assert has_element?(view, "#journal-calendar[data-calendar*='#{start}']")

    assert {:ok, [original]} =
             Ritmica.Scheduling.Windows.list(
               s.owner.id,
               s.org.id,
               s.branch.id,
               Date.range(s.day, s.day),
               [person.id]
             )

    open_existing = fn id ->
      render_click(view, "window-existing", %{"id" => to_string(id), "scope" => "one"})
    end

    open_existing.(original.id)
    assert has_element?(view, "#window-editor", "Изменить окно")

    view |> form("#window-editor-form") |> render_submit(%{"w" => %{"end" => "15:45"}})
    view |> element("#window-editor [phx-click=apply]") |> render_click()

    assert {:ok, [changed]} =
             Ritmica.Scheduling.Windows.list(
               s.owner.id,
               s.org.id,
               s.branch.id,
               Date.range(s.day, s.day),
               [person.id]
             )

    assert DateTime.compare(changed.ends_at, moment(s, ~T[15:45:00])) == :eq

    refute has_element?(view, "#window-editor")
    open_existing.(changed.id)
    view |> element("#window-editor [phx-click=remove]") |> render_click()
    refute has_element?(view, "#window-editor")

    assert {:ok, []} =
             Ritmica.Scheduling.Windows.list(
               s.owner.id,
               s.org.id,
               s.branch.id,
               Date.range(s.day, s.day),
               [person.id]
             )
  end

  test "an employee edits only the visit in the journal's organization with matching local IDs" do
    alias Ritmica.OrganizationStorage
    alias Ritmica.Scheduling.{Booking, Event, Visit}

    first = provisioned_studio("journal-isolation-one")
    second = provisioned_studio("journal-isolation-two")
    employee = account("Reception")

    pages =
      for {s, comment} <- [{first, "Первый комментарий"}, {second, "Второй комментарий"}] do
        grant(s.owner, s.org, employee, :admin, [s.branch])
        trainer = performer(s)
        shift(s, trainer)

        assert {:ok, [id]} =
                 Ritmica.Bookings.book(s.owner.id, s.org.id, "same-local-visit", s.customer.id, [
                   selection(s, moment(s, ~T[10:00:00]), trainer)
                 ])

        assert {:ok, %{revision: revision}} = Visit.get(s.owner.id, s.org.id, id)

        assert {:ok, _} =
                 Visit.change_comment(s.owner.id, s.org.id, id, revision, "seed-comment", comment)

        journal =
          "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}&view=list"

        {id, journal, OrganizationStorage.studio_prefix(s.org.id)}
      end

    [{id, first_path, first_prefix}, {same_id, second_path, second_prefix}] = pages
    assert id == same_id
    conn = staff_conn(employee, "journal-isolation@example.test")

    open_visit = fn path ->
      {:ok, view, _} = live(conn, path)
      view |> element("#open-visit-#{id}") |> render_click()
      target = assert_patch(view)
      uri = URI.parse(target)
      assert uri.path =~ ~r{/visits/#{id}$}
      # The list action opens the full editor. The visit card has the independent comment form.
      query = uri.query |> URI.decode_query() |> Map.delete("edit") |> URI.encode_query()
      render_patch(view, URI.to_string(%{uri | query: query}))
      view
    end

    first_tab = open_visit.(first_path)
    second_tab = open_visit.(second_path)
    assert has_element?(first_tab, "#visit-comment-input", "Первый комментарий")
    assert has_element?(second_tab, "#visit-comment-input", "Второй комментарий")

    first_tab
    |> form("#visit-comment-#{id}", comment: "Новый комментарий первой студии")
    |> render_submit()

    assert has_element?(
             open_visit.(first_path),
             "#visit-comment-input",
             "Новый комментарий первой студии"
           )

    assert has_element?(open_visit.(second_path), "#visit-comment-input", "Второй комментарий")

    assert Repo.get!(Booking, id, prefix: first_prefix).comment ==
             "Новый комментарий первой студии"

    assert Repo.get!(Booking, id, prefix: second_prefix).comment == "Второй комментарий"

    criteria = [booking_id: id, kind: :comment_changed, actor_id: employee.id]

    employee_id = employee.id

    assert %{
             audit_actor_id: ^employee_id,
             audit_initiator: "staff",
             change: %{
               "previous" => "Первый комментарий",
               "current" => "Новый комментарий первой студии"
             }
           } = Repo.get_by!(Event, criteria, prefix: first_prefix)

    refute Repo.get_by(Event, criteria, prefix: second_prefix)
  end

  test "journal operations carry the branch, search day and return filters" do
    alias Ritmica.Scheduling.Calendar
    alias RitmicaWeb.JournalPaths

    s = studio("journal-operation-links")
    staff = Enum.map_join([performer(s, "Первый"), performer(s, "Второй")], ",", & &1.id)
    conn = staff_conn(s.owner, "journal-operation-links@example.test")
    today = Calendar.local_date(DateTime.utc_now(), s.branch)
    past = Date.add(today, -2)
    params = %{"day" => Date.to_iso8601(past), "view" => "list", "staff" => staff}
    journal = JournalPaths.journal_path(s.org.id, s.branch.id, params)
    assert {:ok, view, _} = live(conn, journal)

    refute has_element?(view, "#work-sidebar-nav a[href*='/operations/waitlist']")

    assert has_element?(
             view,
             ".journal-header-icons #journal-more[popovertarget=journal-more-menu]"
           )

    assert has_element?(view, "#journal-more-menu #journal-waitlist", "Лист ожидания")

    assert has_element?(
             view,
             "#journal-more-menu #journal-window-post",
             "Создать картинку свободных окон"
           )

    view |> element("#journal-waitlist") |> render_click()
    assert has_element?(view, "#journal-waitlist-dialog[data-return-focus=journal-more]")

    refute has_element?(view, "#wait-entry-form")
    view |> element("#add-wait-entry", "Поставить в очередь") |> render_click()
    assert has_element?(view, "#wait-entry-dialog[data-return-focus=add-wait-entry]")

    view |> form("#wait-entry-form") |> render_submit()
    assert has_element?(view, "#wait-entry-form [role=alert]")
    view |> element("#wait-entry-dialog [data-group-close]") |> render_click()
    refute has_element?(view, "#journal-waitlist-dialog [role=alert]")
    refute has_element?(view, "#journal-waitlist-dialog [role=status]")
    view |> element("#add-wait-entry") |> render_click()
    refute has_element?(view, "#wait-entry-form [role=alert]")

    view
    |> form("#wait-entry-form", %{"query" => s.customer.name})
    |> render_change(%{"_target" => ["query"]})

    render_click(element(view, "#wait-entry-customer-results button", s.customer.name))
    render_click(element(view, "#wait-entry-form button[phx-click=customer-reset]"))

    phone = "+79990001314"

    view
    |> form("#wait-entry-form", %{"query" => phone})
    |> render_change(%{"_target" => ["query"]})

    render_click(element(view, "#wait-entry-customer-results-create"))
    assert has_element?(view, "#wait-entry-client-phone[value='#{phone}']")

    attrs = %{
      "service_id" => to_string(s.service.id),
      "from_date" => to_string(s.day),
      "to_date" => to_string(s.day),
      "client" => %{"first_name" => "Лид", "last_name" => "Ожидающий"}
    }

    view
    |> form("#wait-entry-form", Map.put(attrs, "to_date", to_string(Date.add(s.day, -1))))
    |> render_submit()

    refute Repo.get_by(Ritmica.Customers.Customer, phone: phone)

    view |> form("#wait-entry-form", attrs) |> render_submit()

    refute has_element?(view, "#wait-entry-dialog")
    assert has_element?(view, "#waitlist-rows .waitlist-table", "Ждёт записи")
    assert has_element?(view, "#journal-waitlist-dialog", "Запрос добавлен.")
    assert Repo.get_by!(Ritmica.Customers.Customer, phone: phone).name == "Лид Ожидающий"
    view |> element("#journal-waitlist-dialog a", "Подобрать время") |> render_click()
    refute has_element?(view, "#waitlist-rows")
    assert has_element?(view, "#find-entry-slots [aria-pressed=true][phx-value-day='#{s.day}']")
    assert has_element?(view, "#wait-entry-picker [data-confirm]", "Убрать из листа ожидания")
    view |> element("#find-entry-slots") |> render_submit(%{"day" => to_string(s.day)})
    view |> element("#wait-entry-picker a", "К списку") |> render_click()
    assert has_element?(view, "#waitlist-rows", "Лид Ожидающий")
    refute has_element?(view, "#wait-entry-picker")
    view |> element("#journal-waitlist-dialog [data-group-close]") |> render_click()
    assert_patch(view, journal)
    refute has_element?(view, "#journal-waitlist-dialog")

    refute has_element?(view, ".journal-topline a", "Свободные окна")

    refute has_element?(view, "#work-sidebar-nav a[href*='/operations/windows']")
    assert has_element?(view, "#work-sidebar-nav a[href*='/online-booking']", "Онлайн-запись")

    view |> element("#journal-window-post") |> render_click()
    assert_patch(view)
    assert has_element?(view, "dialog#journal-window-post-dialog[data-return-focus=journal-more]")

    assert has_element?(
             view,
             "#journal-window-post-dialog",
             "Данный раздел находится в разработке"
           )

    refute has_element?(view, "#window-post-actions, #window-filters")
    view |> element("#journal-window-post-dialog [data-group-close]") |> render_click()
    assert_patch(view, journal)
    refute has_element?(view, "#journal-window-post-dialog")

    Application.put_env(:ritmica, :journal_window_post_editor, true)
    on_exit(fn -> Application.delete_env(:ritmica, :journal_window_post_editor) end)
    view |> element("#journal-window-post") |> render_click()
    assert_patch(view)
    assert has_element?(view, ~s(#window-filters input[name="day"][value="#{today}"]))
    assert has_element?(view, ~s(#window-suggested-day time[datetime="#{today}"]))
    render_submit(element(view, "#window-filters"), %{"day" => to_string(today)})

    assert has_element?(
             view,
             "#window-post-services-search[aria-invalid=true][aria-describedby=window-post-services-search-error]"
           )

    assert has_element?(view, "#window-post-services-search-error", "Выберите услугу")

    render_submit(form(view, "#window-filters"), %{
      "day" => Date.to_iso8601(s.day),
      "service_id" => to_string(s.service.id)
    })

    refute has_element?(view, "#window-suggested-day")
    view |> element("#journal-window-post-dialog [data-group-close]") |> render_click()
    assert_patch(view, journal)
    refute has_element?(view, "#journal-window-post-dialog")

    upcoming = JournalPaths.journal_path(s.org.id, s.branch.id, %{params | "day" => s.day})
    assert {:ok, future, _} = live(conn, upcoming)

    refute has_element?(future, ".journal-topline a", "Свободные окна")

    assert {:ok, available, _} =
             live(
               conn,
               RitmicaWeb.OperationsNavigation.from_journal(
                 s.org.id,
                 :windows,
                 s.branch,
                 s.day,
                 today,
                 %{params | "day" => s.day}
               )
             )

    assert has_element?(available, ~s(#window-filters input[name="day"][value="#{s.day}"]))
    refute has_element?(available, "#window-suggested-day")
  end

  test "the journal keeps the date and draft while history, retry and concurrent edits are handled" do
    s = studio("journal-workplace")
    trainer = performer(s)
    shift(s, trainer)
    first = account("First desk")
    second = account("Second desk")
    grant(s.owner, s.org, first, :admin, [s.branch])
    grant(s.owner, s.org, second, :admin, [s.branch])

    assert {:ok, [id]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "workplace-journal", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    day = Date.to_iso8601(s.day)
    base = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"
    journal = "#{base}?day=#{day}&performer=#{trainer.id}&view=week"
    conn = staff_conn(first, "first-desk@example.test")
    assert {:ok, view, _} = live(conn, journal)
    assert has_element?(view, "#open-visit-#{id}")
    refute has_element?(view, "[role=combobox][aria-controls*=payment_status]")

    visit =
      "/panel/companies/#{s.org.id}/visits/#{id}?day=#{day}&performer=#{trainer.id}&view=week"

    assert view |> element("#open-visit-#{id}") |> render_click() =~ "Комментарий к записи"
    assert_patch(view, visit)
    assert has_element?(view, "#visit-sheet.schedule-record-drawer")
    refute has_element?(view, "#new-booking-sheet")
    render_click(element(view, "#visit-sheet a", "Редактировать"))
    assert assert_patch(view) =~ "edit=1"
    assert has_element?(view, "#new-booking-sheet")
    assert has_element?(view, "#new-booking-sheet.wide-editor > .ritmica-dialog-close")
    render_click(element(view, "#new-booking-sheet [data-close-visit]"))
    assert_patch(view, visit)
    assert has_element?(view, "#visit-sheet .schedule-visit-summary", trainer.name)
    assert has_element?(view, "#visit-sheet #visit-title", s.service.name)
    assert has_element?(view, "#visit-sheet .saved-visit-client", s.customer.name)
    refute has_element?(view, "#visit-sheet a[href^='tel:']")

    assert has_element?(view, "#work-journal")
    refute render(view) =~ s.customer.phone
    form = "form#visit-comment-#{id}"
    render_change(element(view, form), %{"comment" => "Черновик"})
    assert view |> element("#visit-sheet a", "История") |> render_click() =~ "История визита"
    assert has_element?(view, "#{form} textarea", "Черновик")

    assert {:ok, %{revision: revision}} = Ritmica.Scheduling.Visit.get(first.id, s.org.id, id)
    key = Workplace.random_token()

    assert {:ok, _} =
             Ritmica.Scheduling.Visit.change_comment(
               second.id,
               s.org.id,
               id,
               revision,
               Workplace.random_token(),
               "Другой редактор"
             )

    payload = %{"revision" => to_string(revision), "key" => key, "comment" => "Черновик"}
    assert render_submit(element(view, form), payload) =~ "Визит изменился"
    assert has_element?(view, "[data-current-comment]", "Другой редактор")
    assert has_element?(view, "#{form} textarea", "Черновик")

    assert render_hook(element(view, form), "apply-to-current", %{
             "comment" => "Черновик",
             "revision" => to_string(revision + 1)
           }) =~ "Черновик"

    assert_push_event(view, "visit:rebase", %{key: new_key, revision: current})
    retry = %{payload | "revision" => to_string(current), "key" => new_key}
    assert render_submit(element(view, form), retry) =~ "Комментарий сохранён"
    assert render_submit(element(view, form), retry) =~ "Комментарий сохранён"
    assert {:ok, events} = Ritmica.Scheduling.Journal.booking_history(first.id, s.org.id, id)
    assert Enum.count(events, &(&1.kind == :comment_changed)) == 2

    assert view |> element("#visit-sheet a[data-close-visit]") |> render_click() =~
             "Расписание"

    assert_patch(view, journal)
    refute has_element?(view, "#visit-sheet")
    assert has_element?(view, "#open-visit-#{id}")
  end

  test "visit comment can be undone once with a revision check and audit entry" do
    s = studio("journal-comment-undo")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "journal-comment-undo", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    conn = staff_conn(s.owner, "comment-undo@example.test")
    path = "/panel/companies/#{s.org.id}/visits/#{id}?day=#{Date.to_iso8601(s.day)}"
    assert {:ok, view, _} = live(conn, path)
    assert {:ok, %{revision: revision}} = Ritmica.Scheduling.Visit.get(s.owner.id, s.org.id, id)

    assert render_submit(form(view, "#visit-comment-#{id}"), %{
             "revision" => to_string(revision),
             "key" => Workplace.random_token(),
             "comment" => "Новый комментарий"
           }) =~ "Комментарий сохранён"

    assert has_element?(view, "#visit-comment-toast-#{id} [phx-click=undo-comment]", "Отменить")
    render_click(element(view, "#visit-comment-toast-#{id} [phx-click=undo-comment]"))

    assert {:ok, %{comment: nil, revision: restored_revision}} =
             Ritmica.Scheduling.Visit.get(s.owner.id, s.org.id, id)

    assert restored_revision == revision + 2
    refute has_element?(view, "#visit-comment-toast-#{id} [phx-click=undo-comment]")
    assert {:ok, history} = Ritmica.Scheduling.Journal.booking_history(s.owner.id, s.org.id, id)
    assert Enum.count(history, &(&1.kind == :comment_undone)) == 1
    assert {:ok, events} = Ritmica.Audit.list_for_organization(s.owner.id, s.org.id)
    assert Enum.count(events, &(&1.action == "visit.comment_undo" and &1.subject_id == id)) == 1

    assert render_submit(form(view, "#visit-comment-#{id}"), %{
             "revision" => to_string(restored_revision),
             "key" => Workplace.random_token(),
             "comment" => "Ещё один комментарий"
           }) =~ "Комментарий сохранён"

    assert {:ok, _} =
             Ritmica.Scheduling.Visit.change_comment(
               s.owner.id,
               s.org.id,
               id,
               restored_revision + 1,
               Workplace.random_token(),
               "Позднее изменение"
             )

    render(view)
    refute has_element?(view, "#visit-comment-toast-#{id} [phx-click=undo-comment]")

    assert {:ok, %{comment: "Позднее изменение"}} =
             Ritmica.Scheduling.Visit.get(s.owner.id, s.org.id, id)

    assert render_submit(form(view, "#visit-comment-#{id}"), %{
             "revision" => to_string(restored_revision + 2),
             "key" => Workplace.random_token(),
             "comment" => "Третий комментарий"
           }) =~ "Комментарий сохранён"

    token =
      view
      |> element("#visit-comment-toast-#{id} [phx-click=undo-comment]")
      |> render()
      |> then(&Regex.run(~r/phx-value-token="([^"]+)"/, &1))
      |> List.last()

    assert is_binary(token)
    send(view.pid, {:visit_comment_undo_expired, id, token})
    render(view)
    refute has_element?(view, "#visit-comment-toast-#{id} [phx-click=undo-comment]")
  end

  test "the visit editor publishes one change when correcting attendance" do
    alias Ritmica.Bookings
    alias Ritmica.Scheduling.{Booking, Journal, Visit}

    s = studio("journal-correction")
    trainer = performer(s)
    shift(s, trainer)
    actor = s.owner.id
    org = s.org.id

    assert {:ok, [id]} =
             Bookings.book(actor, org, "correction-visit", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    now = DateTime.utc_now()

    Repo.get!(Booking, id)
    |> Ecto.Changeset.change(
      starts_at: DateTime.add(now, -3600),
      ends_at: DateTime.add(now, -1800)
    )
    |> Repo.update!()

    assert {:ok, [^id]} = Bookings.no_show(actor, org, "absence", id, "Absent")
    assert :ok = Phoenix.PubSub.subscribe(Ritmica.PubSub, Visit.topic(org, id))

    conn = staff_conn(s.owner, "journal-correction@example.test")
    assert {:ok, view, _} = live(conn, "/panel/companies/#{org}/visits/#{id}")

    editor = "#visit-actions-#{id}"
    render_click(element(view, "#{editor} button", "Исправить результат"))
    render_click(element(view, "#{editor} button", "Предварительный расчёт"))
    render_submit(form(view, "#{editor}-form", entry: %{reason: "Присутствовал"}))

    assert_receive :visit_changed
    refute_received :visit_changed
    assert %Booking{status: :completed} = Repo.get!(Booking, id)
    assert {:ok, events} = Journal.booking_history(actor, org, id)
    assert Enum.count(events, &(&1.kind == :attendance_corrected)) == 1
  end

  test "new bookings show service groups in the branch's chosen order" do
    alias Ritmica.Catalog

    s = studio("journal-category-order")
    staff = performer(s)
    {:ok, category} = Catalog.create_category(s.owner.id, s.org.id, %{name: "Yoga"})

    {:ok, service} =
      Catalog.create_service(s.owner.id, s.org.id, %{
        name: "Yoga class",
        category_id: category.id,
        duration_minutes: 30
      })

    offer(%{s | service: service}, staff, s.branch)

    assert {:ok, _} =
             Catalog.move_branch_category(
               s.owner.id,
               s.org.id,
               s.branch.id,
               category.id,
               s.service.category_id
             )

    conn = staff_conn(s.owner, "journal-category-order@example.test")
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?new=1&day=#{s.day}"
    {:ok, view, _} = live(conn, path)

    assert view
           |> render()
           |> LazyHTML.from_document()
           |> LazyHTML.query(".appointment-service-group")
           |> LazyHTML.attribute("id") == [
             "appointment-category-#{category.id}",
             "appointment-category-#{s.service.category_id}"
           ]
  end

  test "the individual booking editor excludes group services and points to the group schedule" do
    alias Ritmica.Catalog

    s = provisioned_studio("journal-group-service")

    Ritmica.Organizations.OwnerSetup
    |> Ritmica.Repo.get!(s.org.id)
    |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
    |> Ritmica.Repo.update!()

    {:ok, staff} = Catalog.create_performer(s.owner.id, s.org.id, %{name: "Group trainer"})
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])

    {:ok, group} =
      Catalog.create_service(s.owner.id, s.org.id, %{
        name: "Group class",
        category_id: s.service.category_id,
        duration_minutes: 30,
        service_type: "group",
        capacity: 4
      })

    offer(%{s | service: group}, staff, s.branch)

    conn = staff_conn(s.owner, "journal-group-service@example.test")
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?new=1&day=#{s.day}"
    {:ok, view, _} = live(conn, path)

    refute has_element?(view, "#appointment input[name='entry[service]'][value='#{group.id}']")
    assert has_element?(view, "#new-booking-sheet .appointment-middle", "Групповое расписание")
  end

  test "quick customer creation accepts a phone alone or a surname without a first name" do
    alias RitmicaWeb.CustomerPicker

    assert {:ok, %{"name" => "Без имени"}} =
             CustomerPicker.customer_attrs(%{"phone" => "+79990001122"})

    assert {:ok, %{"name" => "Лукина"}} =
             CustomerPicker.customer_attrs(%{"phone" => "+79990001122", "last_name" => "Лукина"})

    assert {:error, %{phone: _}} = CustomerPicker.customer_attrs(%{"phone" => "+7"})
  end

  test "the booking editor creates one customer with the visit and finds them by email" do
    s = studio("booking-quick-customer")
    staff = performer(s)
    shift(s, staff)
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?new=1&day=#{s.day}"
    conn = staff_conn(s.owner, "quick-customer@example.test")
    {:ok, view, _} = live(conn, path)

    assert has_element?(view, ".appointment-statuses button[aria-pressed=true]", "Ожидание")
    render_click(element(view, ".appointment-statuses button[aria-pressed=true]"))
    assert has_element?(view, ".appointment-statuses button[aria-pressed=true]", "Ожидание")

    phone = "+79990002211"
    search_for_customer(view, phone)
    render_click(element(view, "#appointment-customer-results-create"))
    assert has_element?(view, "#appointment-client-phone[value='#{phone}']")

    form = %{
      first_name: "Тестовый",
      last_name: "клиент",
      phone: phone,
      email: "editor@example.test",
      performer: staff.id,
      service: s.service.id,
      time: "11:00",
      comment: "Новый визит"
    }

    render_submit(form(view, "#new-journal-entry-form", entry: form))
    assert_patch(view)
    customer = Repo.get_by!(Ritmica.Customers.Customer, phone: form.phone)
    assert customer.contact_email == form.email
    booking = Repo.one!(Ritmica.Scheduling.Booking)
    assert booking.customer_id == customer.id
    assert booking.attendance == :waiting

    {:ok, again, _} = live(conn, path)

    again
    |> form("#new-journal-entry-form", entry: %{customer_query: form.email, time: "11:15"})
    |> render_change(%{"_target" => ["entry", "time"]})

    assert has_element?(again, "#appointment-customer-results-create")
    render_click(element(again, "button[phx-click=pick]", "Тестовый клиент"))
    assert has_element?(again, "input[name='entry[time]'][value='11:15']")
    assert has_element?(again, "input[name='entry[customer]'][value='#{customer.id}']")

    render_click(element(again, "button[phx-click=customer-search-again]"))
    unknown = "+79990002212"
    search_for_customer(again, unknown)
    render_click(element(again, "#appointment-customer-results-create"))

    assert again
           |> form("#new-journal-entry-form", entry: %{form | phone: unknown})
           |> render_submit() =~ "Время уже занято или недоступно"

    refute Repo.get_by(Ritmica.Customers.Customer, phone: unknown)
  end

  test "journal status checkboxes apply immediately and preserve the time scale" do
    s = studio("journal-status-scale")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "status-scale", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"

    {:ok, view, _} =
      live(
        staff_conn(s.owner, "status-scale@example.test"),
        "#{path}?day=#{s.day}&view=list&scale=5"
      )

    render_change(view, "journal-statuses", %{"filter" => "statuses"})
    assert assert_patch(view) =~ "statuses=none"
    refute has_element?(view, "#open-visit-#{id}")

    render_change(view, "journal-statuses", %{"statuses" => ["waiting", "payment_hold"]})
    assert assert_patch(view) =~ "scale=5"
    assert has_element?(view, "#open-visit-#{id}")
    assert has_element?(view, "#journal-status-filter input[value=payment_hold][checked]")
    refute has_element?(view, "#journal-status-filter input[value=cancelled][checked]")
  end

  test "list keeps the day and employee selection and switches back to their weekly journal" do
    s = studio("journal-list-staff")
    trainer = performer(s)
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"
    {:ok, view, _} = live(staff_conn(s.owner, "list-staff@example.test"), path)
    choices = ".journal-settings nav[aria-label='Вид расписания']"
    assert has_element?(view, choices <> " a[aria-current=page]", "Журнал")
    view |> element(choices <> " a", "Список") |> render_click()
    assert assert_patch(view) =~ "view=list"

    view
    |> form("#journal-staff-filter form")
    |> render_submit(%{"field" => "staff", "all" => "", "ids" => [to_string(trainer.id)]})

    query = URI.decode_query(URI.parse(assert_patch(view)).query)
    assert query["view"] == "list"
    assert query["day"] == to_string(s.day)
    assert query["staff"] == to_string(trainer.id)
    assert has_element?(view, choices <> " a[aria-current=page]", "Список")
    assert has_element?(view, ".journal-clear-staff[href*='view=list']")
    view |> element(choices <> " a", "Журнал") |> render_click()
    assert assert_patch(view) =~ "view=week"
    assert has_element?(view, choices <> " a[aria-current=page]", "Журнал")
  end

  test "choosing a single employee opens their Monday to Sunday calendar and clearing restores the day" do
    s = studio("weekly-employee-calendar")
    trainer = performer(s, "Анна Белова")
    other = performer(s, "Олег Смирнов")
    day = Date.add(Date.beginning_of_week(s.day), 4)
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"

    conn = staff_conn(s.owner, "weekly-employee@example.test")
    {:ok, view, _} = live(conn, "#{path}?day=#{day}")

    read_grid = fn ->
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#journal-calendar")
      |> LazyHTML.attribute("data-calendar")
      |> List.first()
      |> Jason.decode!()
    end

    assert %{"day" => anchor, "resources" => people, "view" => "day"} = read_grid.()
    assert anchor == Date.to_iso8601(day)

    assert MapSet.new(people, & &1["id"]) ==
             MapSet.new([to_string(trainer.id), to_string(other.id)])

    view
    |> form("#journal-staff-filter form")
    |> render_submit(%{"field" => "staff", "all" => "", "ids" => [to_string(trainer.id)]})

    assert assert_patch(view) =~ "view=week"
    assert %{"view" => "week", "resources" => [%{"id" => id}], "day" => monday} = read_grid.()
    assert id == to_string(trainer.id)
    assert monday == Date.to_iso8601(Date.beginning_of_week(day))
    friday_menu = "#journal-staff-#{trainer.id}-#{day}-menu"

    assert has_element?(
             view,
             "#{friday_menu} button[phx-value-day='#{day}']",
             "Изменить рабочее время"
           )

    refute has_element?(view, "#staff-more-#{trainer.id}-menu button[phx-value-mode=edit]")

    view
    |> form("#journal-staff-filter form")
    |> render_submit(%{
      "field" => "staff",
      "all" => "",
      "ids" => [to_string(trainer.id), to_string(other.id)]
    })

    assert assert_patch(view) =~ "view=day"
    assert %{"day" => ^anchor, "view" => "day"} = read_grid.()

    render_hook(view, "journal-filters", %{"day" => to_string(day), "view" => "week"})
    assert assert_patch(view) =~ "view=day"
    assert %{"day" => ^anchor, "view" => "day", "resources" => ^people} = read_grid.()

    render_patch(view, "#{path}?day=#{day}&staff=#{trainer.id},#{other.id}&view=week")
    assert %{"view" => "day"} = read_grid.()
    render_patch(view, "#{path}?day=#{day}&staff=#{trainer.id}&view=day")
    assert %{"view" => "week", "day" => ^monday} = read_grid.()
    assert has_element?(view, "#journal-staff-filter input[value='#{trainer.id}'][checked]")
    refute has_element?(view, "#journal-staff-filter input[value='#{other.id}'][checked]")

    assert has_element?(
             view,
             "#sidebar-journal-calendar[phx-hook=SidebarJournalCalendar][data-navigation=patch]" <>
               "[data-day='#{day}'][data-week-start='#{monday}']" <>
               "[data-journal*='staff=#{trainer.id}'][data-journal*='view=week']"
           )

    view |> element("a[aria-label='Сбросить выбор сотрудников']") |> render_click()
    assert_patch(view, "#{path}?day=#{day}&view=day")
    assert %{"day" => ^anchor, "view" => "day", "resources" => ^people} = read_grid.()
    assert has_element?(view, "#journal-staff-filter input[name=all][checked]")
    refute has_element?(view, "a[aria-label='Сбросить выбор сотрудников']")

    next_day = Date.add(day, 1)
    render_patch(view, "#{path}?day=#{next_day}&view=day")
    assert has_element?(view, "#sidebar-journal-calendar[data-day='#{next_day}']")
    refute has_element?(view, "#sidebar-journal-calendar[data-week-start]")
  end

  test "journal creation keeps the losing draft and relocation uses the visit revision" do
    s = studio("journal-stage-three")
    trainer = performer(s)
    shift(s, trainer)
    first = account("Desk one")
    second = account("Desk two")
    grant(s.owner, s.org, first, :admin, [s.branch])
    grant(s.owner, s.org, second, :admin, [s.branch])

    day = Date.to_iso8601(s.day)
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"
    journal = "#{path}?day=#{day}&staff=#{trainer.id}&view=week"
    {:ok, a, _} = live(staff_conn(first, "stage3-a@example.test"), journal)
    {:ok, b, _} = live(staff_conn(second, "stage3-b@example.test"), journal)

    for desk <- [a, b] do
      assert render_hook(desk, "calendar-new", %{
               "starts" => "#{day}T11:00:00.000Z",
               "staff_id" => to_string(trainer.id)
             }) =~ "Новая запись"

      assert assert_patch(desk) =~ "new=1"
    end

    entry = %{
      "day" => day,
      "time" => "11:00",
      "performer" => trainer.id,
      "service" => s.service.id,
      "comment" => "Черновик"
    }

    for desk <- [a, b] do
      search_for_customer(desk, s.customer.name)

      render_click(element(desk, "button[phx-click=pick]", s.customer.name))
    end

    a |> form("#new-journal-entry-form", entry: entry) |> render_submit()
    assert_patch(a, journal)
    assert has_element?(a, ".journal-save-result", "Запись создана")
    refute has_element?(a, "#new-booking-sheet")
    a |> element(".journal-save-result a", "К записи") |> render_click()
    visit_path = assert_patch(a)
    assert visit_path =~ "&staff=#{trainer.id}&view=week"
    assert visit_path =~ "/visits/"
    assert has_element?(a, "button", "Сохранить запись")

    assert b |> form("#new-journal-entry-form", entry: entry) |> render_submit() =~
             "Время уже занято или недоступно"

    assert has_element?(b, "textarea[name='entry[comment]']", "Черновик")
    %{id: id, revision: revision} = Repo.one!(Ritmica.Scheduling.Booking)

    render_patch(
      a,
      "/panel/companies/#{s.org.id}/visits/#{id}?day=#{day}&staff=#{trainer.id}&view=week"
    )

    editor = "#visit-actions-#{id}"
    assert a |> element("#{editor} button", "Перенести") |> render_click() =~ "Было"

    assert {:ok, _} =
             Ritmica.Scheduling.Visit.change_comment(
               second.id,
               s.org.id,
               id,
               revision,
               Workplace.random_token(),
               "Другой редактор"
             )

    target = %{day: day, time: "12:00", performer: trainer.id}
    assert a |> form("#{editor}-form", entry: target) |> render_submit() =~ "Визит изменился"

    a |> element("#{editor} button", "Назад к действиям") |> render_click()
    a |> element("#{editor} button", "Перенести") |> render_click()
    a |> form("#{editor}-form", entry: target) |> render_submit()
    destination = assert_patch(a)
    assert destination =~ "&staff=#{trainer.id}&view=week"

    assert %{status: :cancelled} = Repo.get!(Ritmica.Scheduling.Booking, id)

    assert %{comment: "Другой редактор", starts_at: starts_at} =
             Repo.get_by!(Ritmica.Scheduling.Booking, rescheduled_from_id: id)

    assert DateTime.compare(starts_at, moment(s, ~T[12:00:00])) == :eq
    a |> element("#visit-sheet a[data-close-visit]") |> render_click()
    assert_patch(a, journal)
  end

  test "a remounted booking form can replay an unacknowledged submission" do
    s = studio("journal-replay")
    trainer = performer(s)
    shift(s, trainer)
    conn = staff_conn(s.owner, "journal-replay@example.test")
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?new=1&day=#{s.day}"
    {:ok, first, _} = live(conn, path)

    key =
      first
      |> element("#new-journal-entry-form [name=key]")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("value")
      |> hd()

    payload = %{
      "key" => key,
      "operation" => "book",
      "entry" => %{
        "day" => to_string(s.day),
        "time" => "10:00",
        "performer" => to_string(trainer.id),
        "service" => to_string(s.service.id),
        "customer" => to_string(s.customer.id)
      }
    }

    render_hook(with_target(first, "#new-journal-entry"), "save", payload)
    assert_patch(first)
    {:ok, second, _} = live(conn, path)
    render_hook(with_target(second, "#new-journal-entry"), "save", payload)
    assert_patch(second)
    assert has_element?(second, ".journal-save-result", "Запись создана")
    booking = Repo.one!(Ritmica.Scheduling.Booking)
    occupancy = Repo.one!(Ritmica.Scheduling.Occupancy)
    assert occupancy.active && occupancy.id == booking.occupancy_id

    assert DateTime.compare(occupancy.starts_at, DateTime.add(booking.starts_at, -15, :minute)) ==
             :eq

    assert DateTime.compare(occupancy.ends_at, DateTime.add(booking.ends_at, 15, :minute)) == :eq
  end

  test "dragging only moves a booking after confirmation and preserves a concurrent edit" do
    s = studio("journal-confirm-drop")
    from = performer(s, "One")
    to = performer(s, "Two")
    shift(s, from)
    shift(s, to)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "drag-source", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), from)
             ])

    journal = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"
    {:ok, view, _} = live(staff_conn(s.owner, "drag-owner@example.test"), journal)

    drop = %{
      "id" => to_string(id),
      "starts" => "#{s.day}T12:00:00",
      "staff_id" => to_string(to.id)
    }

    render_hook(with_target(view, "#journal-move-editor"), "calendar-move", drop)
    assert has_element?(view, "#journal-move-confirm dd", "One")
    assert has_element?(view, "#journal-move-confirm dd", "Two")
    view |> element("#journal-move-confirm button", "Отмена") |> render_click()
    refute has_element?(view, "#journal-move-confirm")

    assert %{status: :confirmed, performer_id: staff, revision: revision} =
             Repo.get!(Ritmica.Scheduling.Booking, id)

    assert staff == from.id

    render_hook(with_target(view, "#journal-move-editor"), "calendar-move", drop)

    assert {:ok, _} =
             Ritmica.Scheduling.Visit.change_comment(
               s.owner.id,
               s.org.id,
               id,
               revision,
               Workplace.random_token(),
               "Новый комментарий"
             )

    view |> element("#journal-move-confirm button", "Перенести") |> render_click()
    assert has_element?(view, "#journal-move-confirm [role=alert]", "Запись изменилась")
    view |> element("#journal-move-confirm button", "Закрыть") |> render_click()
    assert Repo.aggregate(Ritmica.Scheduling.Booking, :count) == 1

    render_hook(with_target(view, "#journal-move-editor"), "calendar-move", drop)

    assert {:ok, [other]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "competing-drop", s.customer.id, [
               selection(s, moment(s, ~T[12:00:00]), to)
             ])

    view |> element("#journal-move-confirm button", "Перенести") |> render_click()
    assert has_element?(view, "#journal-move-confirm [role=alert]")
    original = Repo.get!(Ritmica.Scheduling.Booking, id)
    assert original.status == :confirmed && original.performer_id == from.id
    assert DateTime.compare(original.starts_at, moment(s, ~T[10:00:00])) == :eq
    view |> element("#journal-move-confirm button", "Закрыть") |> render_click()

    assert {:ok, _} =
             Ritmica.Bookings.cancel(
               s.owner.id,
               s.org.id,
               "release-drop",
               other,
               "Освободить время"
             )

    render_hook(with_target(view, "#journal-move-editor"), "calendar-move", drop)

    key =
      element(view, "#journal-move-confirm [phx-click=confirm-move]")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("phx-value-key")
      |> hd()

    view |> element("#journal-move-confirm button", "Перенести") |> render_click()
    assert has_element?(view, ".journal-save-result", "Запись перенесена")

    assert %{id: new_id, starts_at: starts, performer_id: new_staff, comment: "Новый комментарий"} =
             Repo.get_by!(Ritmica.Scheduling.Booking, rescheduled_from_id: id)

    render_click(with_target(view, "#journal-move-editor"), "confirm-move", %{"key" => key})
    assert Repo.aggregate(Ritmica.Scheduling.Booking, :count) == 3
    assert new_staff == to.id
    assert DateTime.compare(starts, moment(s, ~T[12:00:00])) == :eq
    assert has_element?(view, "#open-visit-#{new_id}")
    refute has_element?(view, "#open-visit-#{id}")
  end

  test "journal starts with staff columns and switches only in settings without losing the day" do
    s = studio("journal-columns")
    journal_space_pair(s)
    conn = staff_conn(s.owner, "journal-columns@example.test")
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"
    {:ok, view, _} = live(conn, path)
    choices = ".journal-topline .journal-settings .journal-grouping"
    assert has_element?(view, choices <> " a[aria-current]", "По сотрудникам")
    refute has_element?(view, ".journal-space-tools a", "По пространствам")
    view |> element(choices <> " a", "По пространствам") |> render_click()
    assert assert_patch(view) =~ "grouping=spaces"
    assert has_element?(view, choices <> " a[aria-current]", "По пространствам")
    assert_journal_mode(view, "Записи")
    view |> element(choices <> " a", "По сотрудникам") |> render_click()
    assert_patch(view, path <> "&view=day")
  end

  test "journal color selector keeps the calendar context and includes unused spaces" do
    s = studio("journal-colors")
    {first, second} = journal_space_pair(s)
    conn = staff_conn(s.owner, "journal-colors@example.test")

    path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}&grouping=spaces&scale=10"

    {:ok, view, _} = live(conn, path)
    assert has_element?(view, ".journal-settings #journal-color [role=combobox]")
    assert has_element?(view, ".journal-settings [aria-controls=journal-color-legend]")
    render_change(element(view, "#journal-color-form"), %{"color" => "space"})
    query = URI.decode_query(URI.parse(assert_patch(view)).query)
    assert %{"color" => "space", "grouping" => "spaces", "scale" => "10"} = query
    assert query["day"] == to_string(s.day)
    assert has_element?(view, "#journal-calendar[data-color=space]")

    [json] =
      view
      |> element("#journal-calendar")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#journal-calendar")
      |> LazyHTML.attribute("data-calendar")

    legend = Jason.decode!(json)["colorLegend"]

    for space <- [first, second] do
      assert Enum.any?(legend, &(&1["space_id"] == space.id && &1["spaceColor"] == space.color))
    end

    {_, _, reads} =
      Ritmica.QueryProbe.capture(fn ->
        render_patch(view, path <> "&mobile_space=#{second.id}")
      end)

    assert :sys.get_state(view.pid).socket.assigns.calendar_data.mobileSpaceId ==
             to_string(second.id)

    refute Enum.any?(
             reads,
             &(Ritmica.QueryProbe.source(&1) in ~w(schedule_rules performer_occupancies bookings))
           )
  end

  test "a space slot prefills the booking and a room-only drop keeps the visit and trainer" do
    s = studio("journal-space-drop")
    trainer = performer(s)
    other_trainer = performer(s, "Other trainer")
    shift(s, trainer)
    shift(s, other_trainer)
    {original, target} = journal_space_pair(s)
    conn = staff_conn(s.owner, "space-drop@example.test")

    path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}&grouping=spaces"

    {:ok, view, _} = live(conn, path)

    render_hook(view, "calendar-new", %{
      "kind" => "booking",
      "starts" => "#{s.day}T12:15:00",
      "space_id" => to_string(target.id)
    })

    assert assert_patch(view) =~ "space_id=#{target.id}"
    assert has_element?(view, "input[name='entry[time]'][value='12:15']")
    assert has_element?(view, ".appointment-schedule #appointment-space")
    assert has_element?(view, "#appointment-space [role=option][aria-selected=true]", target.name)

    {:ok, [id]} =
      Ritmica.Bookings.book(s.owner.id, s.org.id, "space-source", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
        |> Map.merge(%{space_id: original.id, admin_space_required: true})
      ])

    {:ok, view, _} = live(conn, path)

    drop = %{
      "id" => to_string(id),
      "starts" => "#{s.day}T10:00:00",
      "staff_id" => to_string(trainer.id),
      "space_id" => to_string(target.id)
    }

    move = with_target(view, "#journal-move-editor")
    render_hook(move, "calendar-move", %{drop | "staff_id" => to_string(other_trainer.id)})
    assert has_element?(view, "#journal-move-confirm [role=alert]")
    view |> element("#journal-move-confirm button", "Закрыть") |> render_click()

    render_hook(move, "calendar-move", drop)
    assert has_element?(view, "#journal-move-confirm dd", original.name)
    assert has_element?(view, "#journal-move-confirm dd", target.name)
    assert Repo.get!(Ritmica.Scheduling.Booking, id).space_id == original.id
    view |> element("#journal-move-confirm button", "Перенести") |> render_click()
    assert has_element?(view, ".journal-save-result", "Запись перенесена")
    saved = Repo.get!(Ritmica.Scheduling.Booking, id)
    assert saved.space_id == target.id
    assert saved.performer_id == trainer.id
    assert saved.starts_at == moment(s, ~T[10:00:00])
  end

  test "dropping a group between rooms changes the session once for all participants" do
    s = studio("journal-group-space-drop")
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
    trainer = performer(s)
    shift(s, trainer)

    {:ok, service} =
      Ritmica.Catalog.create_service(s.owner.id, s.org.id, %{
        name: "Group drop service",
        category_id: s.service.category_id,
        duration_minutes: 30,
        service_type: "group",
        capacity: 4
      })

    offer(%{s | service: service}, trainer, s.branch)
    {original, target} = journal_space_pair(s)
    start = moment(s, ~T[10:00:00])

    {:ok, %{sessions: [session]}} =
      Ritmica.Scheduling.create_series(s.owner.id, s.org.id, s.branch.id, service.id, %{
        name: "Group drop",
        sessions: [
          %{starts_at: start, performer_id: trainer.id, capacity: 2, space_id: original.id}
        ]
      })

    {:ok, [booking_id]} =
      Ritmica.Bookings.book(s.owner.id, s.org.id, "group-drop-client", s.customer.id, [
        %{branch_id: s.branch.id, session_id: session.id}
      ])

    path =
      "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}&grouping=spaces"

    {:ok, view, _} = live(staff_conn(s.owner, "group-space-drop@example.test"), path)

    render_hook(with_target(view, "#journal-move-editor"), "calendar-move", %{
      "id" => "group-#{session.id}",
      "starts" => "#{s.day}T10:00:00",
      "staff_id" => to_string(trainer.id),
      "space_id" => to_string(target.id)
    })

    assert has_element?(view, "#journal-move-confirm dd", target.name)
    view |> element("#journal-move-confirm button", "Перенести") |> render_click()
    refute has_element?(view, "#journal-move-confirm")
    saved = Repo.get!(Ritmica.Scheduling.Session, session.id)
    assert saved.space_id == target.id
    assert saved.performer_id == trainer.id

    assert {:ok, visit} = Ritmica.Scheduling.Visit.get(s.owner.id, s.org.id, booking_id)
    assert visit.session_id == session.id
    assert visit.performer.id == trainer.id
    assert visit.room == target.name
    assert DateTime.compare(visit.starts_at, start) == :eq
  end

  defp assert_journal_mode(view, label) do
    html = LazyHTML.from_document(render(view))
    assert [_] = LazyHTML.query(html, "#work-journal .journal-topline") |> Enum.to_list()

    assert [_] =
             LazyHTML.query(html, "#journal-calendar[phx-hook=JournalCalendar]") |> Enum.to_list()

    assert [^label] =
             LazyHTML.query(html, ".journal-mode[aria-current=page]")
             |> Enum.map(&String.trim(LazyHTML.text(&1)))

    assert has_element?(view, ".journal-topline #journal-new-booking") == (label == "Записи")
    assert has_element?(view, ".journal-topline #window-service-filter") == (label == "Окна")
  end

  defp journal_space_pair(s) do
    original = Map.put(Ritmica.Spaces.default_attrs(), "name", "Первый зал")
    target = Map.put(Ritmica.Spaces.default_attrs(), "name", "Второй зал")

    {:ok, _} =
      Ritmica.Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Тестовая улица, 1",
        spaces: [original, target]
      })

    {:ok, spaces} = Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

    {Enum.find(spaces, &(&1.name == original["name"])),
     Enum.find(spaces, &(&1.name == target["name"]))}
  end

  test "a break selected in a free slot returns to the journal and splits the free window" do
    s = studio("journal-slot-break")
    trainer = performer(s)
    shift(s, trainer)
    day = Date.to_iso8601(s.day)
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{day}&view=day"
    {:ok, view, _} = live(staff_conn(s.owner, "slot-break@example.test"), path)

    render_hook(view, "calendar-new", %{
      "starts" => "#{day}T11:00:00",
      "staff_id" => to_string(trainer.id),
      "kind" => "break"
    })

    assert assert_patch(view) =~ "kind=break"
    assert has_element?(view, "input[name='entry[end]'][value='11:30']")
    view |> form("#new-journal-entry-form") |> render_submit()
    assert_patch(view, path)
    assert has_element?(view, ".journal-save-result", "Перерыв добавлен")
    refute has_element?(view, "#new-booking-sheet")

    assert {:ok, %{windows: windows}} =
             Ritmica.Scheduling.Journal.free_windows(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.day,
               1,
               %{}
             )

    refute Enum.any?(windows, fn window ->
             DateTime.compare(window.from, moment(s, ~T[11:00:00])) != :gt &&
               DateTime.compare(window.to, moment(s, ~T[11:00:00])) == :gt
           end)

    [calendar] =
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#journal-calendar")
      |> LazyHTML.attribute("data-calendar")

    assert %{"breaks" => [%{"key" => key}]} = Jason.decode!(calendar)
    render_hook(view, "calendar-cancel-break", %{"key" => key <> "-stale"})
    refute has_element?(view, ".journal-save-result", "Перерыв отменён")

    render_hook(view, "calendar-cancel-break", %{"key" => key})
    assert has_element?(view, ".journal-save-result", "Перерыв отменён")
    render_hook(view, "dismiss-journal-result", %{"token" => "outdated"})
    assert has_element?(view, ".journal-save-result", "Перерыв отменён")
    view |> element(".journal-save-result button") |> render_click()
    refute has_element?(view, ".journal-save-result")

    assert {:ok, %{breaks: [], windows: [%{from: from, to: to}]}} =
             Ritmica.Scheduling.Journal.free_windows(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.day,
               1,
               %{}
             )

    assert from == moment(s, ~T[08:00:00]) and to == moment(s, ~T[20:00:00])
  end

  test "visit actions preview and save repeats, add notes once, and enforce the performer scope" do
    s = studio("journal-stage-three-actions")
    trainer = performer(s)
    shift(s, trainer)
    visitor = account("Another performer")
    grant(s.owner, s.org, visitor, :performer, [s.branch])
    own_card = performer(s, "Other instructor")

    {:ok, _} =
      Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, own_card.id, visitor.id)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "journal-source", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    visit_path = "/panel/companies/#{s.org.id}/visits/#{id}"
    {:ok, hidden, _} = live(staff_conn(visitor, "stage3-hidden@example.test"), visit_path)
    refute has_element?(hidden, "#visit-sheet")

    {:ok, view, _} = live(staff_conn(s.owner, "stage3-owner@example.test"), visit_path)
    editor = "#visit-actions-#{id}"
    view |> element("#{editor} button", "Изменить подтверждение") |> render_click()

    assert view |> form("#{editor}-form", entry: %{attendance: "acknowledged"}) |> render_submit() =~
             "Подтвердил"

    view |> element("#{editor} button", "Повторить запись") |> render_click()
    selection = %{day: Date.to_iso8601(Date.add(s.day, 7)), time: "10:00", every: "1", count: "2"}
    view |> form("#{editor}-form", entry: selection) |> render_change()
    assert view |> element("#{editor} button", "Проверить даты") |> render_click() =~ "Свободно"

    assert view |> form("#{editor}-form", entry: selection) |> render_submit() =~
             "Создано повторных записей"

    assert Repo.aggregate(Ritmica.Scheduling.Booking, :count) == 3

    assert view |> element("#visit-sheet a", "Заметки") |> render_click() =~
             "Заметок пока нет"

    assert view
           |> form("#visit-notes-#{id}-form", body: "Заметка смены")
           |> render_submit() =~
             "Заметка смены"

    key = Workplace.random_token()

    assert {:ok, [note]} =
             Ritmica.Notes.create_booking_note(s.owner.id, s.org.id, id, "Повтор", key)

    assert {:ok, [^note]} =
             Ritmica.Notes.create_booking_note(s.owner.id, s.org.id, id, "Повтор", key)

    assert {:ok, [_, _]} = Ritmica.Notes.booking_notes(s.owner.id, s.org.id, id)

    assert {:error, :not_found} =
             Ritmica.Notes.create_booking_note(visitor.id, s.org.id, id, "Чужая", key)
  end

  test "branch opening hours determine the window defaults and closed weekdays" do
    s = studio("journal-branch-hours")
    performer(s)
    conn = staff_conn(s.owner, "hours-owner@example.test")
    path = "/panel/companies/#{s.org.id}/settings/locations?branch=#{s.branch.id}"
    weekday = to_string(Date.day_of_week(s.day))
    legacy = %{"days" => [weekday], "from" => "12:35", "to" => "13:00"}

    {:ok, _} =
      Ritmica.Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        "opening_hours" => legacy
      })

    {:ok, settings, _} = live(conn, path)
    form = "#editor-branch-#{s.branch.id}"
    assert has_element?(settings, "input[name='opening_hours[#{weekday}][enabled]'][checked]")
    assert has_element?(settings, "input[name='opening_hours[#{weekday}][from]'][value='12:35']")
    other = to_string(Date.day_of_week(Date.add(s.day, 2)))

    hours =
      Map.new(1..7, fn index ->
        day = to_string(index)

        {day,
         %{
           "enabled" => to_string(day in [weekday, other]),
           "from" => if(day == other, do: "08:00", else: "12:35"),
           "to" => "13:00"
         }}
      end)

    settings |> form(form, %{"opening_hours" => hours}) |> render_submit()

    assert {:ok, %{opening_hours: ^hours}} =
             Ritmica.Organizations.get_branch(s.owner.id, s.org.id, s.branch.id)

    journal = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?mode=windows"
    {:ok, view, _} = live(conn, journal <> "&day=#{s.day}&window=1")
    assert has_element?(view, "#window-editor [name='w[start]'][value='12:35']")
    assert has_element?(view, "#window-editor [name='w[end]'][value='13:00']")
    assert has_element?(view, "#journal-calendar")

    {:ok, early, _} = live(conn, journal <> "&day=#{Date.add(s.day, 2)}&window=1")
    assert has_element?(early, "#window-editor [name='w[start]'][value='08:00']")

    {:ok, closed, _} = live(conn, journal <> "&day=#{Date.add(s.day, 1)}")
    assert has_element?(closed, ".work-hint", "Локация закрыта в этот день")
    refute has_element?(closed, "#journal-calendar")
  end

  test "booking action opens the booking form directly" do
    s = studio("journal-create")
    conn = staff_conn(s.owner, "issue-owner@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal")

    refute has_element?(view, "#journal-sale-menu")
    view |> element("#journal-new-booking", "Добавить запись") |> render_click()
    assert has_element?(view, "#new-booking-sheet")
  end

  defp search_for_customer(view, query) do
    view
    |> form("#new-journal-entry-form", entry: %{customer_query: query})
    |> render_change(%{"_target" => ["entry", "customer_query"]})
  end
end
