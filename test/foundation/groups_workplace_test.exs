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

    for label <- ["Услуги", "Категории", "Групповые занятия"] do
      assert has_element?(view, "#branch-service-tabs a", label)
    end

    assert has_element?(view, "#branch-service-tabs a[aria-current=page]", "Групповые занятия")
    refute has_element?(view, "#work-sidebar-nav", "Курсы и серии")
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

    view |> form("#group-dates", Map.take(input, ~w(service mode))) |> render_change()
    assert view |> form("#group-dates", input) |> render_change() =~ "Даты занятий"
    view |> form("#group-dates", input) |> render_submit()
    assert assert_patch(view) =~ "series="
    assert render(view) =~ "Reformer course"
    assert [first, second] = Repo.all(Ritmica.Scheduling.Session) |> Enum.sort_by(& &1.id)

    view |> form("#group-dates", %{"mode" => "dates"}) |> render_change()

    add =
      Map.take(input, ~w(trainer capacity time))
      |> Map.merge(%{"mode" => "dates", "dates" => [to_string(Date.add(s.day, 14))]})

    view |> form("#group-dates", add) |> render_submit()
    assert assert_patch(view) =~ "series="
    assert render(view) =~ "Даты добавлены"
    assert length(Repo.all(Ritmica.Scheduling.Session)) == 3

    assert view
           |> form("#group-replacement", %{
             "session" => to_string(first.id),
             "scope" => "one",
             "trainer" => to_string(substitute.id)
           })
           |> render_submit() =~ "Новый тренер"

    assert render_click(element(view, "[phx-click=replace-confirm]")) =~ "Тренер заменён"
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

    assert {:ok, _} =
             Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes, :payments])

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
    groups = "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/groups"
    card = "#{groups}?day=#{s.day}&session=#{first.id}"
    assert {:ok, view, _} = live(conn, card)

    assert view |> form("[phx-change=participant-search]", %{"q" => "Second"}) |> render_change() =~
             "Second"

    render_click(element(view, "#group-customer-#{second.id}"))
    assert view |> form("#group-participant-book") |> render_submit() =~ "Занято 2 / 2"

    alias Ritmica.Scheduling.Booking
    b = Repo.get_by!(Booking, customer_id: second.id)

    assert view |> form("#group-attendance-#{a}", %{"state" => "acknowledged"}) |> render_submit() =~
             "Подтвердил"

    assert Repo.get!(Booking, a).attendance == :acknowledged
    assert Repo.reload!(b).attendance == :waiting

    assert {:error, {:live_redirect, %{to: visit_path}}} =
             render_click(element(view, "#group-participant-#{a} a", "К записи"))

    assert {:ok, visit, _} = live(conn, visit_path)

    assert visit
           |> form("#visit-notes-#{a}-form", entry: %{body: "Нужен коврик"})
           |> render_submit() =~ "Нужен коврик"

    assert {:ok, []} = Ritmica.Notes.booking_notes(s.owner.id, s.org.id, b.id)
    assert {:ok, [%{body: "Нужен коврик"}]} = Ritmica.Notes.booking_notes(s.owner.id, s.org.id, a)

    assert {:error, {:live_redirect, %{to: ^card}}} =
             render_click(
               element(visit, "#visit-sheet [data-close-visit][aria-label='Закрыть визит']")
             )

    assert {:ok, view, _} = live(conn, card)

    assert view
           |> form("#group-cancel-preview", %{"reason" => "Студия закрыта"})
           |> render_submit() =~
             "Участников к отмене 2"

    assert preview_path = assert_patch(view)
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
    assert Repo.get!(Booking, a).status == :cancelled
    assert Repo.reload!(b).status == :cancelled
    assert Repo.get!(Booking, other).status == :confirmed
    assert Repo.reload!(first).cancelled_at
    refute Repo.reload!(next).cancelled_at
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
