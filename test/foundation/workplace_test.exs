defmodule Ritmica.WorkplaceTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Identity, Mail, Workplace}

  @endpoint RitmicaWeb.Endpoint

  defmodule Adapter do
    def deliver(envelope) do
      send(self(), {:work_mail, envelope})
      {:accepted, "workplace-test"}
    end
  end

  setup do
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, Adapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)
  end

  test "work code is bound to the browser and purpose, and logout revokes the token" do
    s = studio("work-account")
    email = "owner@example.test"
    assert {:ok, _} = Workplace.provision_address(s.owner.id, email)
    browser = Workplace.random_token()

    assert {:ok, id} = Workplace.issue(email, "staff", browser, {127, 0, 0, 1})
    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: text}}

    [code] = Regex.run(~r/\b\d{6}\b/, text)
    assert {:error, :invalid_code} = Workplace.verify("staff", Workplace.random_token(), id, code)
    assert {:error, :invalid_code} = Workplace.verify("operator", browser, id, code)
    assert {:ok, token} = Workplace.verify("staff", browser, id, code)
    assert {:error, :invalid_code} = Workplace.verify("staff", browser, id, code)
    assert {:error, :unauthenticated} = Workplace.authenticate(token, "operator")
    assert {:ok, %{account_id: account}} = Workplace.authenticate(token, "staff")
    assert account == s.owner.id
    assert :ok = Workplace.revoke(token)
    assert {:error, :unauthenticated} = Workplace.authenticate(token, "staff")
  end

  test "a bulk operation code is tied to its actor and the preview digest" do
    s = studio("bulk-step-up")
    trainer = performer(s)
    shift(s, trainer)

    admin = account("Administrator")
    member = grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:ok, _} = Workplace.provision_address(admin.id, "bulk@example.test")

    alias Ritmica.ShiftCancellations
    actor = admin.id
    org = s.org.id

    assert {:error, :forbidden} =
             ShiftCancellations.preview(actor, org, s.branch.id, trainer.id, s.day)

    assert {:ok, _} = Identity.set_bulk_cancellation_access(s.owner.id, org, member.id, true)
    assert {:ok, preview} = ShiftCancellations.preview(actor, org, s.branch.id, trainer.id, s.day)
    browser = Workplace.random_token()

    assert {:ok, challenge} =
             ShiftCancellations.request_code(
               actor,
               org,
               preview.id,
               preview.digest,
               browser,
               {127, 0, 0, 1}
             )

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)

    assert {:error, :invalid_confirmation} =
             ShiftCancellations.confirm_code(
               actor,
               org,
               preview.id,
               "another-version",
               browser,
               challenge,
               code
             )

    assert {:ok, proof} =
             ShiftCancellations.confirm_code(
               actor,
               org,
               preview.id,
               preview.digest,
               browser,
               challenge,
               code
             )

    assert {:ok, _} = Identity.set_bulk_cancellation_access(s.owner.id, org, member.id, false)

    assert {:error, :forbidden} =
             ShiftCancellations.confirm(actor, org, preview.id, preview.digest, proof)
  end

  test "guest is redirected and an open visit loses access after revocation" do
    studio = studio("work-live")
    trainer = performer(studio)
    shift(studio, trainer)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(studio.owner.id, studio.org.id, "live", studio.customer.id, [
               selection(studio, moment(studio, ~T[10:00:00]), trainer)
             ])

    org = studio.org.id
    path = "/admin/organizations/#{org}/visits/#{id}"
    assert redirected_to(get(build_conn(), path)) == "/admin/sign-in"

    admin = account("Desk")
    grant(studio.owner, studio.org, admin, :admin, [studio.branch])
    assert {:ok, _} = Workplace.provision_address(admin.id, "desk@example.test")
    browser = Workplace.random_token()

    assert {:ok, challenge} =
             Workplace.issue("desk@example.test", "staff", browser, {127, 0, 0, 1})

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)
    assert {:ok, token} = Workplace.verify("staff", browser, challenge, code)

    conn = Plug.Test.init_test_session(build_conn(), %{"workplace_staff" => token})
    assert {:ok, view, html} = live(conn, path)
    assert html =~ "Комментарий"

    assert view
           |> form("form#visit-comment-#{id}", %{"comment" => "Сохранено в LiveView"})
           |> render_submit() =~ "Комментарий сохранён"

    assert_push_event(view, "visit:saved", %{
      key: first_key,
      next_key: next_key,
      revision: revision
    })

    refute first_key == next_key

    assert render_submit(view, "save-comment", %{
             "revision" => Integer.to_string(revision),
             "key" => next_key,
             "comment" => "Уточнение"
           }) =~ "Комментарий сохранён"

    assert {:ok, %{comment: "Уточнение", revision: latest}} =
             Ritmica.Scheduling.Visit.get(admin.id, org, id)

    assert latest == revision + 1

    assert {:ok, _} = Identity.revoke_member(studio.owner.id, org, admin.id)
    assert_redirect(view, "/admin/sign-in")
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
    base = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal"
    journal = "#{base}?day=#{day}&performer=#{trainer.id}&view=week"
    conn = staff_conn(first, "first-desk@example.test")
    assert {:ok, view, _} = live(conn, journal)
    assert has_element?(view, "#open-visit-#{id}")
    refute has_element?(view, "select[name=payment_status]")

    visit =
      "/admin/organizations/#{s.org.id}/visits/#{id}?day=#{day}&performer=#{trainer.id}&view=week"

    assert view |> element("#open-visit-#{id}") |> render_click() =~ "Комментарий к записи"
    assert_patch(view, visit)
    assert has_element?(view, "#visit-sheet .saved-visit-time", trainer.name)
    assert has_element?(view, "#visit-sheet .saved-visit-service", s.service.name)
    assert has_element?(view, "#visit-sheet .saved-visit-client", s.customer.name)
    refute has_element?(view, "#visit-sheet a[href^='tel:']")

    assert has_element?(view, "#work-journal")
    refute render(view) =~ s.customer.phone
    form = "form#visit-comment-#{id}"
    render_change(view, "validate-comment", %{"comment" => "Черновик"})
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
    assert render_submit(view, "save-comment", payload) =~ "Визит изменился"
    assert has_element?(view, "[data-current-comment]", "Другой редактор")
    assert has_element?(view, "#{form} textarea", "Черновик")

    assert render_hook(view, "apply-to-current", %{
             "comment" => "Черновик",
             "revision" => to_string(revision + 1)
           }) =~ "Черновик"

    assert_push_event(view, "visit:rebase", %{key: new_key, revision: current})
    retry = %{payload | "revision" => to_string(current), "key" => new_key}
    assert render_submit(view, "save-comment", retry) =~ "Комментарий сохранён"
    assert render_submit(view, "save-comment", retry) =~ "Комментарий сохранён"
    assert {:ok, events} = Ritmica.Scheduling.Journal.booking_history(first.id, s.org.id, id)
    assert Enum.count(events, &(&1.kind == :comment_changed)) == 2

    assert view |> element("#visit-sheet a", "Вернуться в журнал") |> render_click() =~ "Журнал"
    assert_patch(view, journal)
    refute has_element?(view, "#visit-sheet")
    assert has_element?(view, "#open-visit-#{id}")
  end

  test "the booking editor can create and keep one customer before staff selection" do
    s = studio("booking-quick-customer")
    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal?new=1"
    {:ok, view, _} = live(staff_conn(s.owner, "quick-customer@example.test"), path)
    assert has_element?(view, "#new-journal-entry-editor[data-initial-panel=time]")
    render_click(element(view, "#new-journal-entry button", "Новый клиент"))

    [key] =
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("input[name=customer_key]")
      |> LazyHTML.attribute("value")

    attrs = %{"name" => "Тестовый клиент", "phone" => "+79990002211"}
    view |> form("#new-journal-entry-customer", customer: attrs) |> render_submit()

    assert {:ok, customer} =
             Ritmica.Customers.create(s.owner.id, s.org.id, s.branch.id, attrs, key)

    assert is_nil(customer.performer_id)
    assert has_element?(view, "input[name='entry[customer]'][value='#{customer.id}'][checked]")

    %{id: id} = Repo.get_by!(Ritmica.Customers.Customer, phone: attrs["phone"])
    assert id == customer.id
  end

  test "journal status checkboxes apply immediately and preserve the time scale" do
    s = studio("journal-status-scale")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, [id]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "status-scale", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal"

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

  test "sidebar workdays saves several shifts and opens that employee's week" do
    s = studio("sidebar-workdays")
    person = performer(s)
    day = Date.beginning_of_month(s.day)
    next = Date.add(day, 1)
    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal"
    {:ok, view, _} = live(staff_conn(s.owner, "workdays@example.test"), "#{path}?day=#{day}")

    view |> element("#workdays-#{person.id}") |> render_click()
    assert has_element?(view, "#workdays-dialog", person.name)

    for date <- [day, next] do
      view |> element("#workdays-dialog button[phx-value-date='#{date}']") |> render_click()
    end

    assert {:error, {:live_redirect, %{to: to}}} =
             view
             |> form("#workdays-dialog form", starts: "10:00", ends: "17:00")
             |> render_submit()

    assert URI.decode_query(URI.parse(to).query) == %{
             "day" => to_string(day),
             "view" => "week",
             "staff" => to_string(person.id)
           }

    assert {:ok, rows} =
             Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)

    assert Enum.map(rows, &{&1.day, &1.starts_at, &1.ends_at}) |> Enum.sort() ==
             [{day, ~T[10:00:00], ~T[17:00:00]}, {next, ~T[10:00:00], ~T[17:00:00]}]

    assert {:ok, []} =
             Ritmica.Scheduling.add_workdays(
               s.owner.id,
               s.org.id,
               s.branch.id,
               person.id,
               [day, next],
               ~T[10:00:00],
               ~T[17:00:00]
             )

    closed = Date.add(day, 3)
    rule(s, person, %{day: closed, kind: :closed})
    {:ok, rows} = Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)

    assert {:error, :day_unavailable} =
             Ritmica.Scheduling.add_workdays(
               s.owner.id,
               s.org.id,
               s.branch.id,
               person.id,
               [Date.add(day, 2), closed],
               ~T[10:00:00],
               ~T[17:00:00]
             )

    assert {:ok, ^rows} =
             Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)
  end

  test "choosing a single employee opens their Monday to Sunday calendar and clearing restores the day" do
    s = studio("weekly-employee-calendar")
    trainer = performer(s, "Анна Белова")
    other = performer(s, "Олег Смирнов")
    day = Date.add(Date.beginning_of_week(s.day), 4)
    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal"

    {:ok, view, _} =
      live(staff_conn(s.owner, "weekly-employee@example.test"), "#{path}?day=#{day}")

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

    view |> element("#journal-staff-filter a", trainer.name) |> render_click()
    assert assert_patch(view) =~ "view=week"
    assert %{"view" => "week", "resources" => [%{"id" => id}], "day" => monday} = read_grid.()
    assert id == to_string(trainer.id)
    assert monday == Date.to_iso8601(Date.beginning_of_week(day))

    view |> element("#journal-staff-filter a", other.name) |> render_click()
    assert assert_patch(view) =~ "view=day"
    assert %{"day" => ^anchor, "view" => "day"} = read_grid.()

    render_hook(view, "journal-filters", %{"day" => to_string(day), "view" => "week"})
    assert assert_patch(view) =~ "view=day"
    assert %{"day" => ^anchor, "view" => "day", "resources" => ^people} = read_grid.()

    render_patch(view, "#{path}?day=#{day}&staff=#{trainer.id},#{other.id}&view=week")
    assert %{"view" => "day"} = read_grid.()
    render_patch(view, "#{path}?day=#{day}&staff=#{trainer.id}&view=day")
    assert %{"view" => "week"} = read_grid.()
    assert has_element?(view, "ritmica-calendar[data-journal*='staff=#{trainer.id}']")
    render_patch(view, "#{path}?day=#{day}&view=week")
    assert %{"view" => "day"} = read_grid.()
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
    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal"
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
      "customer" => s.customer.id,
      "comment" => "Черновик"
    }

    a |> form("#new-journal-entry-form", entry: entry) |> render_submit()
    assert_patch(a, journal)
    assert has_element?(a, ".journal-save-result", "Запись создана")
    refute has_element?(a, "#new-booking-sheet")
    a |> element(".journal-save-result a", "Открыть визит") |> render_click()
    visit_path = assert_patch(a)
    assert visit_path =~ "&staff=#{trainer.id}&view=week"
    assert visit_path =~ "/visits/"

    assert b |> form("#new-journal-entry-form", entry: entry) |> render_submit() =~
             "Время уже занято или недоступно"

    assert has_element?(b, "textarea[name='entry[comment]']", "Черновик")
    %{id: id, revision: revision} = Repo.one!(Ritmica.Scheduling.Booking)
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
    a |> element("#visit-sheet a", "Вернуться в журнал") |> render_click()
    assert_patch(a, journal)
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

    journal = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal?day=#{s.day}"
    {:ok, view, _} = live(staff_conn(s.owner, "drag-owner@example.test"), journal)

    drop = %{
      "id" => to_string(id),
      "starts" => "#{s.day}T12:00:00",
      "staff_id" => to_string(to.id)
    }

    render_hook(view, "calendar-move", drop)
    assert has_element?(view, "#journal-move-confirm dd", "One")
    assert has_element?(view, "#journal-move-confirm dd", "Two")
    view |> element("#journal-move-confirm button", "Отмена") |> render_click()
    refute has_element?(view, "#journal-move-confirm")

    assert %{status: :confirmed, performer_id: staff, revision: revision} =
             Repo.get!(Ritmica.Scheduling.Booking, id)

    assert staff == from.id

    render_hook(view, "calendar-move", drop)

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

    render_hook(view, "calendar-move", drop)
    view |> element("#journal-move-confirm button", "Перенести") |> render_click()
    assert has_element?(view, ".journal-save-result", "Запись перенесена")

    assert %{id: new_id, starts_at: starts, performer_id: new_staff, comment: "Новый комментарий"} =
             Repo.get_by!(Ritmica.Scheduling.Booking, rescheduled_from_id: id)

    assert new_staff == to.id
    assert DateTime.compare(starts, moment(s, ~T[12:00:00])) == :eq
    assert has_element?(view, "#open-visit-#{new_id}")
    refute has_element?(view, "#open-visit-#{id}")
  end

  test "a break selected in a free slot returns to the journal and splits the free window" do
    s = studio("journal-slot-break")
    trainer = performer(s)
    shift(s, trainer)
    day = Date.to_iso8601(s.day)
    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal?day=#{day}&view=day"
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
  end

  test "visit actions preview and save repeats, add notes once, and enforce the performer scope" do
    s = studio("journal-stage-three-actions")
    trainer = performer(s)
    shift(s, trainer)
    visitor = account("Another performer")
    grant(s.owner, s.org, visitor, :performer, [s.branch])

    assert {:ok, [id]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "journal-source", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    visit_path = "/admin/organizations/#{s.org.id}/visits/#{id}"
    {:ok, hidden, _} = live(staff_conn(visitor, "stage3-hidden@example.test"), visit_path)
    refute has_element?(hidden, "#visit-sheet")

    {:ok, view, _} = live(staff_conn(s.owner, "stage3-owner@example.test"), visit_path)
    editor = "#visit-actions-#{id}"
    view |> element("#{editor} button", "Отметить посещение") |> render_click()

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
             "Внутренних заметок пока нет"

    assert view
           |> form("#visit-notes-#{id}-form", entry: %{body: "Заметка смены"})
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

  test "journal quick actions issue a pass and certificate for the selected customer" do
    s = studio("journal-issue")
    conn = staff_conn(s.owner, "issue-owner@example.test")

    assert {:ok, view, _} =
             live(conn, "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal")

    for {kind, terms, label} <- [
          {"pass", %{visits: 5}, "Абонемент"},
          {"certificate", %{rubles: 250}, "Подарочный сертификат"}
        ] do
      view |> element(".journal-sales [phx-value-kind='#{kind}']") |> render_click()
      view |> element("#journal-sale-dialog [phx-click=prepare]") |> render_click()
      assert has_element?(view, "#journal-sale-dialog[open] option[value='#{s.customer.id}']")

      view
      |> form("#journal-sale-dialog form", Map.put(terms, :customer, s.customer.id))
      |> render_submit()

      assert has_element?(view, "#journal-sale-dialog [role=status]", label)
      view |> element("#journal-sale-dialog [data-group-close]") |> render_click()
    end
  end

  test "the sidebar keeps authorized destinations and the selected branch across workspaces" do
    alias RitmicaWeb.{GroupsLive, OperationsLive, StudioLive}

    s = studio("shared-navigation")
    branch = add_branch(s, "West")
    assert {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])

    journal = "/admin/organizations/#{s.org.id}/branches/#{branch.id}/journal"
    clients = OperationsLive.path(s.org.id, :clients, branch.id)
    settings = StudioLive.path(s.org.id, "services", branch.id)
    groups = GroupsLive.path(s.org.id, branch.id)
    conn = staff_conn(s.owner, "owner-navigation@example.test")

    for path <- [journal, clients, settings, groups] do
      assert {:ok, view, _} = live(conn, path)

      if path == journal do
        assert has_element?(view, ".journal-profile", s.owner.name)
        assert has_element?(view, ".journal-profile form[action='/admin/sign-out']")
        assert has_element?(view, ".journal-add-person[href*='add_shift=1']")
      else
        refute has_element?(view, ".journal-topline")
      end

      assert has_element?(view, "#work-branch-menu a[href*='add_branch=1']", "Добавить")
      assert has_element?(view, "#work-branch-menu form[action='/admin/sign-out']")
      assert has_element?(view, ".work-branch-trigger", branch.name)
      assert has_element?(view, ".work-sidebar [data-theme-toggle]")
      assert has_element?(view, "#work-sidebar-nav a[aria-current=page][href='#{path}']")

      for href <- [journal, clients, settings, groups] do
        assert has_element?(view, "#work-sidebar-nav a[href='#{href}']")
      end
    end

    user = account("Trainer navigation")
    grant(s.owner, s.org, user, :performer, [branch])
    trainer_conn = staff_conn(user, "trainer-navigation@example.test")
    assert {:ok, view, _} = live(trainer_conn, clients)
    assert has_element?(view, "#work-sidebar-nav a[href='#{journal}']", "Мой график")
    refute has_element?(view, "#work-branch-menu a", s.branch.name)
    refute has_element?(view, "#work-sidebar-nav a[href='#{settings}']")
    refute has_element?(view, "#work-sidebar-nav a[href='#{groups}']")
  end

  test "a performer with one membership goes to their working day" do
    s = studio("single-performer-workplace")
    user = account("Only performer")
    grant(s.owner, s.org, user, :performer, [s.branch])
    conn = staff_conn(user, "only-performer@example.test")

    path = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal"
    assert {:error, {:redirect, %{to: ^path}}} = live(conn, "/admin")
    assert {:ok, view, html} = live(conn, path)
    assert html =~ "Мой график"
    assert html =~ "На этот день визитов нет"
    assert has_element?(view, ".journal-profile", user.name)
    refute has_element?(view, ".journal-add-person")
    refute has_element?(view, ".journal-settings a", "Лист ожидания")
    refute has_element?(view, "nav[aria-label='Вид журнала']")
    refute has_element?(view, "select[name=payment_status]")
  end

  test "an invitation shows only its authorized summary and reopens an accepted workplace" do
    s = studio("workplace-invite")
    target = account("Invited desk")
    wrong = account("Another desk")
    grant(s.owner, s.org, wrong, :admin, [s.branch])

    assert {:ok, %{token: token}} =
             Identity.invite(s.owner.id, s.org.id, target.id, :admin, [s.branch.id])

    guest = Plug.Test.init_test_session(build_conn(), %{"workplace_invite" => token})
    assert html_response(get(guest, "/admin/sign-in"), 200) =~ "Приглашение"
    assert html_response(get(guest, "/admin/sign-in"), 200) =~ s.branch.name

    wrong_conn = staff_conn(wrong, "other-invite@example.test", %{"workplace_invite" => token})
    assert {:ok, view, html} = live(wrong_conn, "/admin")
    assert html =~ "Сменить аккаунт"

    refute has_element?(
             view,
             "section[aria-label='Рабочее приглашение'] button",
             "Принять приглашение"
           )

    target_conn = staff_conn(target, "invited-desk@example.test", %{"workplace_invite" => token})
    assert {:ok, _, html} = live(target_conn, "/admin")
    assert html =~ "Принять приглашение"
    assert {:ok, _} = Identity.accept_invitation(target.id, token)
    assert {:ok, _, html} = live(target_conn, "/admin")
    assert html =~ "Открыть кабинет"
  end

  test "operator resumes the contacts wizard and a repeated creation yields one studio" do
    operator = operator()
    conn = work_conn(operator, "operator-stage02@example.test", "operator")
    assert {:ok, view, html} = live(conn, "/operator")
    assert html =~ "Пока нет подключённых организаций"

    assert {:error, {:live_redirect, %{to: draft_url}}} =
             view |> element("button", "Подключить организацию") |> render_click()

    assert {:ok, draft, _} = live(conn, draft_url)

    assert render_submit(draft, "save", %{"revision" => "1", "direction" => "next"}) =~
             "Проверьте это поле"

    contacts = %{
      "revision" => "1",
      "direction" => "next",
      "name" => "Студия на Неве",
      "contact_name" => "Руководитель",
      "email" => "office-stage02@example.test",
      "position" => "Управляющая"
    }

    assert render_submit(draft, "save", contacts) =~ "Получатель приглашения"
    assert {:ok, list, _} = live(conn, "/operator?tab=drafts")
    assert has_element?(list, "a[href='#{draft_url}']", "Продолжить")
    assert {:ok, resumed, html} = live(conn, draft_url)
    assert html =~ "Получатель приглашения"

    assert render_submit(resumed, "save", %{
             "revision" => "2",
             "direction" => "next",
             "owner_name" => "Владелец",
             "owner_email" => "owner-stage02@example.test",
             "branch_name" => "Первый филиал",
             "time_zone" => "Europe/Moscow"
           }) =~ "Создать кабинет"

    request = %{"revision" => "3", "direction" => "finish"}
    assert render_submit(resumed, "save", request) =~ "Кабинет создан"
    assert render_submit(resumed, "save", request) =~ "Кабинет создан"

    assert {:ok, [%{id: org}]} = Ritmica.Organizations.list_for_operator(operator.id)

    assert {:ok, %{position: "Управляющая"}} =
             Ritmica.Organizations.get_onboarding_card(operator.id, org)

    assert {:ok, %{id: invitation, accepted: false}} = Identity.owner_invitation(operator.id, org)

    assert {:ok, access, html} = live(conn, "/operator/organizations/#{org}?tab=access")
    assert html =~ "Ожидает принятия"
    refute html =~ "owner-stage02@example.test"

    assert access |> element("button", "Отправить повторно") |> render_click() =~ "В очереди"
    assert {:ok, %{id: replaced}} = Identity.owner_invitation(operator.id, org)
    assert replaced != invitation
  end

  test "studio forms give an invited performer a branch, priced service and available shift" do
    s = studio("stage02-settings")
    org = s.org.id
    branch = s.branch.id
    conn = staff_conn(s.owner, "settings-stage02@example.test")
    root = "/admin/organizations/#{org}/settings"

    assert {:ok, team, _} = live(conn, "#{root}/team")

    assert render_submit(team, "save", %{"editor" => "performer", "name" => "Мария Тренер"}) =~
             "Мария Тренер"

    assert {:ok, [trainer]} = Ritmica.Catalog.list_performers(s.owner.id, org)

    assert render_submit(team, "save", %{
             "editor" => "assign",
             "performer_id" => to_string(trainer.id)
           }) =~ "Сохранено."

    assert render_submit(team, "save", %{
             "editor" => "invite",
             "role" => "performer",
             "name" => "Мария Тренер",
             "email" => "trainer-stage02@example.test",
             "performer_id" => to_string(trainer.id),
             "branch_ids" => [to_string(branch)]
           }) =~ "Ожидает принятия"

    assert {:ok, [%{account_id: nil}]} = Ritmica.Catalog.list_performers(s.owner.id, org)

    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        delivery = Ritmica.Repo.get!(Ritmica.Mail.SystemDelivery, job.args["delivery_id"])
        delivery.system_purpose == "workplace_invite" && delivery.status == "pending"
      end)

    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: "trainer-stage02@example.test", text: invitation}}
    [_, token] = Regex.run(~r/\?token=([\w-]+)/, invitation)

    assert {:ok, linked} =
             Workplace.find_or_provision("trainer-stage02@example.test", "Мария Тренер")

    assert {:ok, %{role: :performer}} = Identity.accept_invitation(linked, token)
    assert {:ok, [%{account_id: ^linked}]} = Ritmica.Catalog.list_performers(s.owner.id, org)

    assert {:ok, services, _} = live(conn, "#{root}/services")

    payload = %{
      "editor" => "offering",
      "service_id" => to_string(s.service.id),
      "performer_id" => to_string(trainer.id),
      "price" => "1250,50",
      "currency" => "RUB"
    }

    assert render_submit(services, "save", payload) =~ "1250,50 RUB"

    assert {:ok, schedule, _} = live(conn, "#{root}/schedule?day=#{s.day}")

    assert render_submit(schedule, "save", %{
             "editor" => "schedule-rule",
             "kind" => "shift",
             "day" => to_string(s.day),
             "starts_at" => "09:00",
             "ends_at" => "12:00"
           }) =~ "09:00"

    assert render_submit(schedule, "availability", %{"service" => to_string(s.service.id)}) =~
             "09:15"

    another = studio("stage02-scope")

    assert {:ok, blocked, html} =
             live(conn, "/admin/organizations/#{another.org.id}/settings/team")

    assert html =~ "Нет доступа"
    refute has_element?(blocked, "form#editor-performer-new")
  end

  test "confirmation recalculates an occupied shift and requires a new challenge when the plan changes" do
    s = studio("stage02-shift")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, [_]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "first", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    email = "shift-stage02@example.test"
    conn = staff_conn(s.owner, email)
    path = "/admin/organizations/#{s.org.id}/settings/schedule?day=#{s.day}"
    assert {:ok, view, _} = live(conn, path)
    assert render_click(view, "preview-shift", %{}) =~ "Индивидуальные визиты 1"
    preview_url = assert_patch(view)
    refute preview_url == path
    assert {:ok, resumed, _} = live(conn, preview_url)

    age_workplace_challenges(s.owner.id)
    assert render_click(resumed, "request-shift-code", %{}) =~ "Код отправлен"
    code = shift_code(email)

    assert {:ok, [_]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "another", s.customer.id, [
               selection(s, moment(s, ~T[12:00:00]), trainer)
             ])

    assert render_submit(resumed, "confirm-shift", %{"phrase" => "Снять смену: 1", "code" => code}) =~
             "Состав смены изменился"

    assert render(resumed) =~ "Индивидуальные визиты 2"
    refute has_element?(resumed, "input[name=code]")

    age_workplace_challenges(s.owner.id)
    assert render_click(resumed, "request-shift-code", %{}) =~ "Код отправлен"
    fresh = shift_code(email)

    assert render_submit(resumed, "confirm-shift", %{
             "phrase" => "Снять смену: 2",
             "code" => fresh
           }) =~
             "Ход операции"

    assert has_element?(resumed, "button", "Обновить ход операции")
  end

  defp age_workplace_challenges(actor) do
    import Ecto.Query
    age = DateTime.add(DateTime.utc_now(), -61, :second)

    Ritmica.Repo.update_all(from(c in Workplace.Challenge, where: c.account_id == ^actor),
      set: [inserted_at: age]
    )
  end

  defp shift_code(email) do
    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        delivery = Ritmica.Repo.get!(Ritmica.Mail.SystemDelivery, job.args["delivery_id"])
        delivery.status == "pending"
      end)

    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: text}}
    assert text =~ "Код подтверждения массовой отмены"
    [code] = Regex.run(~r/\b\d{6}\b/, text)
    code
  end

  test "customer operations respect the contact boundary and return from a visit" do
    alias Ritmica.{Bookings, Customers}
    alias RitmicaWeb.OperationsLive

    s = studio("stage-four-clients")
    trainer = performer(s)
    shift(s, trainer)
    admin = account("Front desk")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    alternate = add_branch(s, "Other branch")

    {:ok, _} =
      Customers.create(s.owner.id, s.org.id, alternate.id, %{
        name: "Hidden client",
        phone: "+79991111111"
      })

    {:ok, [visit]} =
      Bookings.book(s.owner.id, s.org.id, "client-history", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    base = OperationsLive.path(s.org.id, :clients, s.branch.id)
    conn = staff_conn(admin, "desk-clients@example.test")
    {:ok, view, html} = live(conn, base)
    assert html =~ s.customer.name
    refute html =~ s.customer.phone
    refute html =~ "Hidden client"
    refute has_element?(view, "a", "Обмен с Excel")

    assert render_change(element(view, "#customer-search"), %{"query" => s.customer.phone}) =~
             "Клиенты не найдены"

    assert render_change(element(view, "#customer-search"), %{"query" => s.customer.name}) =~
             s.customer.name

    assert {:ok, view, _} = live(conn, "#{base}&client=#{s.customer.id}&tab=notes")

    assert render_submit(element(view, "#customer-note"), %{"body" => "Prefers mornings"}) =~
             "Prefers mornings"

    assert {:ok, card, _} = live(conn, "#{base}&client=#{s.customer.id}")

    assert {:error, {:live_redirect, %{to: visit_path}}} =
             render_click(element(card, "a", "Открыть визит"))

    assert visit_path =~ "/visits/#{visit}?from_client="
    assert {:ok, panel, _} = live(conn, visit_path)

    assert has_element?(
             panel,
             "#visit-sheet a[aria-label='Закрыть визит'][href='#{OperationsLive.path(s.org.id, :clients, s.branch.id, %{"client" => s.customer.id})}']"
           )

    edit_path = "#{base}&client=#{s.customer.id}&tab=edit"
    assert {:ok, editor, _} = live(conn, edit_path)
    assert {:ok, stale, _} = live(conn, edit_path)
    render_submit(element(editor, "#customer-editor"), %{"name" => "Updated by first editor"})

    assert_patch(
      editor,
      OperationsLive.path(s.org.id, :clients, s.branch.id, %{"client" => s.customer.id})
    )

    html = render_submit(element(stale, "#customer-editor"), %{"name" => "Unsaved draft"})
    assert html =~ "Карточку изменили в другом окне"
    assert html =~ "Updated by first editor"
    assert html =~ "Unsaved draft"

    assert {:ok, %{name: "Updated by first editor"}} =
             Customers.get(s.owner.id, s.org.id, s.customer.id)

    assert {:ok, _view, denied} = live(conn, "#{base}&exchange=1")
    assert denied =~ "Операция недоступна"
  end

  test "Excel import restores mixed row results and repeats the same operation" do
    alias Ritmica.DataExchange
    alias RitmicaWeb.OperationsLive

    s = studio("stage-four-exchange")
    conn = staff_conn(s.owner, "exchange-owner@example.test")
    path = OperationsLive.path(s.org.id, :clients, s.branch.id, %{"exchange" => "1"})
    {:ok, view, _} = live(conn, path)

    {:ok, bytes} =
      DataExchange.workbook(:customers, [["Imported", "+79991230000"], ["Broken", "no"]])

    upload_workbook(view, bytes)
    render_submit(element(view, "#import-workbook"))
    operation_path = assert_patch(view)
    operation = URI.decode_query(URI.parse(operation_path).query)["operation"]
    assert :ok = DataExchange.process(String.to_integer(operation))
    assert render_click(element(view, "#import-result button")) =~ "Успешно: 1 · С ошибками: 1"
    assert {:ok, view, html} = live(conn, operation_path)
    assert html =~ "Успешно: 1 · С ошибками: 1"
    assert html =~ "Введите корректный телефон"

    upload_workbook(view, bytes)
    render_submit(element(view, "#import-workbook"))
    assert_patch(view, operation_path)
    render_click(element(view, "button", "Подготовить файл"))

    href =
      view
      |> element("a", "Скачать .xlsx")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a")
      |> LazyHTML.attribute("href")
      |> List.first()

    assert conn |> get(href) |> response(200) |> byte_size() > 0

    {:ok, _audit, html} = live(conn, OperationsLive.path(s.org.id, :audit, s.branch.id))
    assert html =~ "Скачана выгрузка Excel"
    assert html =~ "Запущен импорт Excel"
  end

  test "free-window preview rejects a selected time that was booked elsewhere" do
    alias Ritmica.Bookings
    alias RitmicaWeb.OperationsLive

    s = studio("stage-four-windows")
    trainer = performer(s)
    shift(s, trainer)
    conn = staff_conn(s.owner, "windows-owner@example.test")
    {:ok, view, _} = live(conn, OperationsLive.path(s.org.id, :windows, s.branch.id))

    opts = %{
      "day" => Date.to_iso8601(s.day),
      "service_id" => to_string(s.service.id),
      "performer_id" => to_string(trainer.id)
    }

    render_submit(element(view, "#window-filters"), opts)

    starts = moment(s, ~T[10:00:00])
    selected = "#{trainer.id}:#{s.service.id}:#{DateTime.to_unix(starts, :microsecond)}"
    assert has_element?(view, "input[type=checkbox][value='#{selected}']")
    render_change(element(view, "#window-selection"), %{"slots" => [selected]})
    html = render_submit(element(view, "#window-selection"), %{"slots" => [selected]})
    assert html =~ "Скачать картинку"
    refute html =~ "Скопировать ссылку"

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "taken-window", s.customer.id, [
               selection(s, starts, trainer)
             ])

    assert render_submit(element(view, "#window-selection"), %{"slots" => [selected]}) =~
             "Окно уже занято"

    refute has_element?(view, "input[type=checkbox][value='#{selected}']")
  end

  defmodule WaitSMSAdapter do
    def send(:sms, message) do
      Kernel.send(self(), {:wait_sms, message})
      {:accepted, "wait-sms-test"}
    end

    def status(:sms, _, "wait-sms-test"), do: :delivered
  end

  test "waitlist checks a slot again before sending and tracks an accepted SMS to delivery" do
    alias Ritmica.{Bookings, Publication, Waitlist}
    alias RitmicaWeb.OperationsLive

    s = studio("stage-four-wait")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)

    for {key, value} <- [
          notification_adapter: WaitSMSAdapter,
          channel_providers: %{default: %{sms: %{login: "test", api_key: "test", sign: "test"}}}
        ] do
      before = Application.fetch_env(:ritmica, key)
      Application.put_env(:ritmica, key, value)

      on_exit(fn ->
        case before do
          {:ok, value} -> Application.put_env(:ritmica, key, value)
          :error -> Application.delete_env(:ritmica, key)
        end
      end)
    end

    {:ok, entry} =
      Waitlist.add(s.owner.id, s.org.id, %{
        customer_id: s.customer.id,
        branch_id: s.branch.id,
        service_id: s.service.id,
        performer_id: trainer.id,
        from_date: s.day,
        to_date: s.day
      })

    blocked = moment(s, ~T[10:00:00])
    free = moment(s, ~T[12:00:00])

    key = fn moment ->
      "#{trainer.id}:#{s.service.id}:#{DateTime.to_unix(moment, :microsecond)}"
    end

    conn = staff_conn(s.owner, "wait-owner@example.test")
    path = OperationsLive.path(s.org.id, :waitlist, s.branch.id, %{"entry" => entry.id})
    {:ok, view, _} = live(conn, path)

    assert render_submit(element(view, "#find-entry-slots"), %{"day" => Date.to_iso8601(s.day)}) =~
             "••••4567"

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "filled-wait-slot", s.customer.id, [
               selection(s, blocked, trainer)
             ])

    assert render_submit(element(view, "#invite-sms"), %{"slot" => key.(blocked)}) =~
             "Окно уже занято"

    assert all_enqueued(worker: Waitlist.SMSWorker) == []

    assert render_submit(element(view, "#invite-sms"), %{"slot" => key.(free)}) =~
             "поставлено в очередь"

    assert render_submit(element(view, "#invite-sms"), %{"slot" => key.(free)}) =~
             "поставлено в очередь"

    assert [job] = all_enqueued(worker: Waitlist.SMSWorker)
    assert {:snooze, 60} = Waitlist.SMSWorker.perform(job)
    assert_receive {:wait_sms, %{body: body}}
    assert body =~ "/form?invite="
    assert :ok = Waitlist.SMSWorker.perform(job)
    assert :ok = Waitlist.SMSWorker.perform(job)
    refute_received {:wait_sms, _}

    assert render_click(element(view, "#wait-entry-picker button", "Обновить доставку")) =~
             "Доставлено"

    assert {:ok, _} = Ritmica.SlotPost.create(s.owner.id, s.org.id, [selection(s, free, trainer)])
    later = moment(s, ~T[15:00:00])

    assert {:ok, pending_id} =
             Waitlist.invite_sms(s.owner.id, s.org.id, entry.id, trainer.id, later)

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "filled-after-queue", s.customer.id, [
               selection(s, later, trainer)
             ])

    pending_job =
      Enum.find(all_enqueued(worker: Waitlist.SMSWorker), &(&1.args["id"] == pending_id))

    assert :ok = Waitlist.SMSWorker.perform(pending_job)
    refute_received {:wait_sms, _}

    assert {:ok, [%{id: ^pending_id, status: "unavailable"} | _]} =
             Waitlist.sms_deliveries(s.owner.id, s.org.id, s.branch.id)

    {:ok, notices, _} = live(conn, OperationsLive.path(s.org.id, :notifications, s.branch.id))
    assert has_element?(notices, "[id^=wait-delivery-]", "Доставлено")

    render_submit(element(notices, "#notify-form-reminder"), %{
      "event" => "reminder",
      "hours" => "12",
      "email" => "on"
    })

    assert {:ok, rules} = Ritmica.Notifications.list_rules(s.owner.id, s.org.id)

    assert Enum.any?(
             rules,
             &(&1.event == :reminder && &1.channel == :email && &1.enabled &&
                 &1.lead_minutes == 720)
           )
  end

  defp upload_workbook(view, data) do
    upload =
      file_input(view, "#import-workbook", :workbook, [
        %{
          name: "customers.xlsx",
          content: data,
          type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        }
      ])

    assert render_upload(upload, "customers.xlsx") =~ "customers.xlsx"
  end

  test "group dates open the same card from series and journal; adding and replacement keep the other dates" do
    s = studio("stage05-series")
    trainer = performer(s)
    substitute = performer(s, "Substitute")
    shift(s, trainer)
    shift(s, substitute)
    assert {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
    conn = staff_conn(s.owner, "series-stage05@example.test")
    groups = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/groups"

    assert {:ok, view, html} = live(conn, "#{groups}?day=#{s.day}")
    assert html =~ "На эту неделю занятий нет."
    render_click(element(view, "#group-create"))
    assert assert_patch(view) =~ "create=1"

    input = %{
      "name" => "Reformer course",
      "service" => to_string(s.service.id),
      "trainer" => to_string(trainer.id),
      "capacity" => "2",
      "mode" => "weekly",
      "day" => to_string(s.day),
      "time" => "10:00",
      "interval" => "1",
      "count" => "2"
    }

    assert render_change(view, "date-input", input) =~ "Даты занятий"
    assert render_submit(view, "save-dates", input) =~ "Reformer course"
    assert assert_patch(view) =~ "series="
    assert [first, second] = Repo.all(Ritmica.Scheduling.Session) |> Enum.sort_by(& &1.id)

    add = Map.merge(input, %{"mode" => "dates", "dates" => [to_string(Date.add(s.day, 14))]})
    assert render_submit(view, "save-dates", add) =~ "Даты добавлены"
    assert assert_patch(view) =~ "series="
    assert length(Repo.all(Ritmica.Scheduling.Session)) == 3

    assert render_submit(view, "replace-preview", %{
             "session" => to_string(first.id),
             "scope" => "one",
             "trainer" => to_string(substitute.id)
           }) =~ "Новый тренер"

    assert render_click(view, "replace-confirm", %{}) =~ "Тренер заменён"
    assert Repo.reload!(first).performer_id == substitute.id
    assert Repo.reload!(second).performer_id == trainer.id

    assert render_click(element(view, "#group-session-#{first.id}")) =~ "Занято 0 / 2"
    card_path = assert_patch(view)
    assert card_path =~ "session=#{first.id}"

    journal =
      "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal?day=#{s.day}&view=list"

    assert {:ok, calendar, _} = live(conn, journal)
    assert has_element?(calendar, "#open-group-#{first.id}")

    assert {:error, {:live_redirect, %{to: from_journal}}} =
             render_click(calendar, "calendar-open", %{"id" => "group-#{first.id}"})

    assert from_journal =~ "session=#{first.id}"
    assert {:ok, _, from_calendar} = live(conn, from_journal)
    assert from_calendar =~ "Занято 0 / 2"
    assert from_calendar =~ "Substitute"

    outsider = studio("stage05-other")
    outsider_conn = staff_conn(outsider.owner, "other-stage05@example.test")
    assert {:ok, _, denied} = live(outsider_conn, card_path)
    assert denied =~ "Занятия недоступны"
    refute denied =~ "Substitute"
  end

  test "group attendance and notes stay with one participant and cancelling a date preserves the series" do
    s = studio("stage05-participants")
    trainer = performer(s)
    shift(s, trainer)
    assert {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])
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

    email = "participants-stage05@example.test"
    conn = staff_conn(s.owner, email)
    groups = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/groups"
    card = "#{groups}?day=#{s.day}&session=#{first.id}"
    assert {:ok, view, _} = live(conn, card)

    assert render_change(view, "participant-search", %{"q" => "Second"}) =~ "Second"
    render_click(element(view, "#group-customer-#{second.id}"))
    assert view |> form("#group-participant-book") |> render_submit() =~ "Занято 2 / 2"

    alias Ritmica.Scheduling.Booking
    b = Repo.get_by!(Booking, customer_id: second.id)

    assert view |> form("#group-attendance-#{a}", %{"state" => "acknowledged"}) |> render_submit() =~
             "Подтвердил"

    assert Repo.get!(Booking, a).attendance == :acknowledged
    assert Repo.reload!(b).attendance == :waiting

    assert {:error, {:live_redirect, %{to: visit_path}}} =
             render_click(element(view, "#group-participant-#{a} a", "Визит и заметки"))

    assert {:ok, visit, _} = live(conn, visit_path)

    assert visit
           |> form("#visit-notes-#{a}-form", entry: %{body: "Нужен коврик"})
           |> render_submit() =~ "Нужен коврик"

    assert {:ok, []} = Ritmica.Notes.booking_notes(s.owner.id, s.org.id, b.id)
    assert {:ok, [%{body: "Нужен коврик"}]} = Ritmica.Notes.booking_notes(s.owner.id, s.org.id, a)

    assert {:error, {:live_redirect, %{to: ^card}}} =
             render_click(element(visit, "#visit-sheet .work-close[data-close-visit]"))

    assert {:ok, view, _} = live(conn, card)

    assert render_submit(view, "cancel-preview", %{"reason" => "Студия закрыта"}) =~
             "Участников к отмене 2"

    assert assert_patch(view) =~ "operation="
    age_workplace_challenges(s.owner.id)
    assert render_click(element(view, "#group-cancel-code")) =~ "Код отправлен"

    assert view
           |> form("#group-cancel-confirm", %{"code" => shift_code(email)})
           |> render_submit() =~ "Отмена выполняется"

    assert %{id: operation} =
             Repo.get_by!(Ritmica.Payments.ShiftCancellation, session_id: first.id)

    assert {:ok, _} = Ritmica.ShiftCancellations.process(operation)

    assert {:ok, _, reopened} = live(conn, card)
    assert reopened =~ "Отмена завершена"
    assert Repo.get!(Booking, a).status == :cancelled
    assert Repo.reload!(b).status == :cancelled
    assert Repo.get!(Booking, other).status == :confirmed
    assert Repo.reload!(first).cancelled_at
    refute Repo.reload!(next).cancelled_at
  end

  test "reports reconcile closed visits and refunds and payroll preserves reviewed revisions" do
    alias Ritmica.{Bookings, Organizations, Payroll, Payments, Reports}
    alias RitmicaWeb.ReportsLive

    s = studio("reports-workplace")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    day = Date.to_iso8601(s.day)
    period = %{"starts_on" => day, "ends_on" => day}

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, org, [:payments, :reports_and_payroll])

    trainer = performer(s, "Тренер")
    shift(s, trainer)
    other = add_branch(s)
    other_trainer = performer(s, "Другой тренер", other)
    shift(s, other_trainer, %{starts_at: ~T[08:00:00], ends_at: ~T[10:00:00]}, other)

    assert {:ok, [completed, cancelled]} =
             Bookings.book(actor, org, "reports-visits", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer),
               selection(s, moment(s, ~T[11:00:00]), trainer)
             ])

    assert {:ok, _} = Payments.charge(actor, org, "reports-cash", [completed, cancelled], :cash)
    # Mark the paid visit closed in the fixture while keeping its original report cohort and slot.
    Ritmica.Repo.get!(Ritmica.Scheduling.Booking, completed)
    |> Ecto.Changeset.change(status: :completed)
    |> Ritmica.Repo.update!()

    assert {:ok, _} = Bookings.cancel(actor, org, "reports-cancel", cancelled, "cancelled")

    conn = staff_conn(s.owner, "reports-owner@example.test")
    assert {:ok, report, _} = live(conn, ReportsLive.path(org, :branch_report, branch, period))
    assert render(element(report, "#report-revenue tbody")) =~ "3 000 ₽"
    assert render(element(report, "#report-revenue tbody")) =~ "1 500 ₽"
    assert render(element(report, ".report-metrics")) =~ "8,3 %"
    assert has_element?(report, ".report-breakdown div", "Завершённые")

    assert {:ok, network, _} = live(conn, ReportsLive.path(org, :network_report, branch, period))
    assert render(element(network, "#report-network tfoot")) =~ "7,1 %"
    assert render(element(network, "#report-branch-#{other.id}")) =~ "0 %"
    assert render(element(network, "#report-branch-#{other.id}")) =~ "Нет данных"
    render_submit(network, "filters", Map.put(period, "branches", [to_string(branch)]))
    refute has_element?(network, "#report-branch-#{other.id}")
    assert render(element(network, "#report-network tfoot")) =~ "8,3 %"
    assert render_submit(network, "filters", period) =~ "Выберите хотя бы один доступный филиал"
    assert has_element?(network, "#report-network tfoot", "8,3 %")

    assert {:error, :not_found} =
             Reports.network(actor, org, s.day, s.day, [branch, other.id + 100_000])

    other_studio = %{s | branch: other}

    assert {:ok, [zero_visit]} =
             Bookings.book(actor, org, "reports-zero", s.customer.id, [
               selection(other_studio, moment(other_studio, ~T[09:00:00]), other_trainer)
             ])

    assert {:ok, _} = Payments.charge(actor, org, "reports-zero-charge", [zero_visit], :cash)
    assert {:ok, _} = Bookings.cancel(actor, org, "reports-zero-refund", zero_visit, "cancelled")
    assert {:ok, zero, _} = live(conn, ReportsLive.path(org, :branch_report, other.id, period))
    assert has_element?(zero, ".report-metric strong", "0 ₽")
    assert has_element?(zero, "#report-revenue tbody td", "0 ₽")

    assert {:ok, rules, _} = live(conn, ReportsLive.path(org, :payroll_rules, branch))
    render_click(element(rules, "#payroll-add-rule"))

    params = %{
      "name" => "Ставка тренера",
      "starts_on" => day,
      "ends_on" => day,
      "description" => "Сумма за период"
    }

    assert render_submit(form(rules, "#payroll-rule-form", params)) =~ "Ставка тренера"
    assert {:ok, [rule]} = Payroll.rules(actor, org)
    assert {:ok, ^rule} = Payroll.create_rule(actor, org, params)

    assert {:ok, payroll, _} =
             live(conn, ReportsLive.path(org, :payroll_calculation, branch, period))

    refute has_element?(payroll, "option", "Другой тренер")
    render_click(element(payroll, "button[phx-value-kind=bonus]"))
    render_click(element(payroll, "button[phx-value-kind=penalty]"))

    inputs =
      Map.merge(period, %{
        "rule" => to_string(rule.id),
        "performer" => to_string(trainer.id),
        "currency" => "RUB",
        "base" => "5000,05",
        "adjustments" => %{
          "0" => %{"kind" => "bonus", "amount" => "700,10", "reason" => "Подмена"},
          "1" => %{"kind" => "penalty", "amount" => "300,05", "reason" => "Корректировка"}
        }
      })

    assert render_submit(form(payroll, "#payroll-calculation", inputs)) =~ "5 400,10 ₽"
    assert {:ok, []} = Payroll.history(actor, org, branch, s.day, s.day)

    changed = Map.put(inputs, "base", "6000")
    render_change(form(payroll, "#payroll-calculation", changed))
    refute has_element?(payroll, "button[value=record]")

    assert render_submit(payroll, "calculate", Map.put(changed, "action", "record")) =~
             "рассчитайте итог заново"

    assert {:ok, []} = Payroll.history(actor, org, branch, s.day, s.day)

    render_submit(form(payroll, "#payroll-calculation", inputs))
    assert render_submit(payroll, "calculate", Map.put(inputs, "action", "record")) =~ "Ревизия 1"
    assert render_submit(payroll, "calculate", Map.put(inputs, "action", "record")) =~ "Ревизия 1"
    assert {:ok, [revision]} = Payroll.history(actor, org, branch, s.day, s.day)

    render_submit(form(payroll, "#payroll-calculation", changed))

    assert render_submit(payroll, "calculate", Map.put(changed, "action", "record")) =~
             "Ревизия 2"

    render_click(element(payroll, "a", "Открыть историю расчётов"))
    assert has_element?(payroll, "#payroll-history")
    render_click(element(payroll, "#payroll-open-#{revision.id}"))
    assert render(element(payroll, "#payroll-sheet")) =~ "Подмена"
    assert render(element(payroll, "#payroll-sheet")) =~ "Ставка тренера"

    admin = account("Reports administrator")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    admin_conn = staff_conn(admin, "reports-admin@example.test")

    assert {:ok, _, html} =
             live(admin_conn, ReportsLive.path(org, :branch_report, branch, period))

    assert html =~ "Отчёт по филиалу"
    refute html =~ "История расчётов"

    for {section, bid} <- [
          network_report: branch,
          payroll_history: branch,
          branch_report: other.id
        ] do
      assert {:ok, _, denied} = live(admin_conn, ReportsLive.path(org, section, bid, period))
      assert denied =~ "Раздел или филиал недоступен"
    end

    executor = account("Reports executor")
    grant(s.owner, s.org, executor, :performer, [s.branch])
    executor_conn = staff_conn(executor, "reports-executor@example.test")

    assert {:ok, _, denied} =
             live(executor_conn, ReportsLive.path(org, :branch_report, branch, period))

    assert denied =~ "Раздел или филиал недоступен"
    operator_conn = work_conn(s.operator, "reports-operator@example.test", "operator")

    assert {:error, {:redirect, %{to: "/admin/sign-in"}}} =
             live(operator_conn, ReportsLive.path(org, :branch_report, branch, period))
  end

  defp staff_conn(account, email, extra_session \\ %{}) do
    work_conn(account, email, "staff", extra_session)
  end

  defp work_conn(account, email, purpose, extra_session \\ %{}) do
    assert {:ok, _} = Workplace.provision_address(account.id, email)
    browser = Workplace.random_token()
    assert {:ok, challenge} = Workplace.issue(email, purpose, browser, {127, 0, 0, 1})

    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        delivery = Ritmica.Repo.get!(Ritmica.Mail.SystemDelivery, job.args["delivery_id"])
        delivery.system_purpose == "workplace_login" && delivery.system_key == challenge
      end)

    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: ^email, text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)
    assert {:ok, token} = Workplace.verify(purpose, browser, challenge, code)

    session =
      extra_session
      |> Map.put("workplace_#{purpose}", token)
      |> Map.put("workplace_browser", browser)

    Plug.Test.init_test_session(build_conn(), session)
  end
end
