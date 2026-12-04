defmodule Ritmica.GroupsWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  import Ritmica.WorkplaceFixtures,
    only: [capture_workplace_mail: 0, staff_conn: 2, age_workplace_challenges: 1, shift_code: 1]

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
end
