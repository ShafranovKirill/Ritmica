defmodule Ritmica.ScheduleCreationEditorTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.{Access, Bookings, Catalog, Organizations, Repo}
  alias Ritmica.Organizations.OwnerSetup
  alias Ritmica.Scheduling.{Calendar, Groups, Occupancy, Visit}

  @endpoint RitmicaWeb.Endpoint
  @editor "#group-series-form"

  setup do
    capture_workplace_mail()
    studio = provisioned_studio("schedule-creation")

    OwnerSetup
    |> Repo.get!(studio.org.id)
    |> Ecto.Changeset.change(setup_owner_id: studio.owner.id, setup_step: :complete)
    |> Repo.update!()

    assert {:ok, _} =
             Organizations.set_blocks(studio.operator.id, studio.org.id, [
               :group_classes,
               :online_booking
             ])

    assert {:ok, _} =
             Catalog.update_service(studio.owner.id, studio.org.id, studio.service.id, %{
               service_type: "group",
               capacity: 6
             })

    {:ok, [default]} =
      Ritmica.Spaces.list_spaces(studio.owner.id, studio.org.id, studio.branch.id)

    studio = Map.put(studio, :space_id, default.id)
    trainer = performer(studio)
    shift(studio, trainer)

    %{
      studio: studio,
      trainer: trainer,
      base: "/panel/companies/#{studio.org.id}/locations/#{studio.branch.id}"
    }
  end

  test "the group action opens the three-column editor and creates one date", ctx do
    %{studio: studio, trainer: trainer, base: base} = ctx
    conn = staff_conn(studio.owner, "single-group-editor@example.test")
    {:ok, view, _} = live(conn, base <> "/groups?day=#{studio.day}")
    render_click(element(view, "#group-create"))

    assert has_element?(view, "#group-schedule-dialog.schedule-editor-modal")
    assert has_element?(view, "#group-schedule-dialog.wide-editor > .ritmica-dialog-close")
    refute has_element?(view, "#group-schedule-dialog .studio-create-dialog-header")
    assert has_element?(view, @editor <> " .schedule-editor-grid > .schedule-editor-timing")
    assert has_element?(view, @editor <> " .schedule-editor-grid > .schedule-editor-panel")
    assert has_element?(view, ".schedule-editor-timing #group-space-1")
    refute has_element?(view, "#group-period-end")

    render_click(element(view, "#group-series-form button[phx-click=customer-search]"))

    render_change(element(view, @editor), %{
      "customer_query" => "Светлана Тестова",
      "_target" => ["customer_query"]
    })

    render_click(element(view, "#series-customer-results-create"))
    assert has_element?(view, "#series-client-first-name[value='Светлана']")
    assert has_element?(view, "#series-client-last-name[value='Тестова']")

    values = %{
      "first" => to_string(studio.day),
      "rows" => %{"1" => interval(trainer, studio.space_id)}
    }

    render_change(element(view, @editor), values)
    render_submit(element(view, @editor), Map.put(values, "client", %{"phone" => "+79990001311"}))

    assert dates(studio) == [studio.day]

    assert {:ok, [summary]} = Groups.schedules(studio.owner.id, studio.org.id, studio.branch.id)

    assert {:ok, %{dates: [%{session: session, seats: 1}]}} =
             Groups.series(studio.owner.id, studio.org.id, studio.branch.id, summary.series.id)

    assert {:ok, %{participants: [%{name: "Светлана Тестова"}]}} =
             Groups.session(studio.owner.id, studio.org.id, studio.branch.id, session.id)
  end

  test "the schedule rejects a repeated phone even with another participant name",
       %{studio: studio, trainer: trainer, base: base} do
    conn = staff_conn(studio.owner, "group-shared-phone@example.test")
    {:ok, view, _} = live(conn, base <> "/groups?day=#{studio.day}&schedule=1")
    render_click(element(view, "#group-series-form button[phx-click=customer-search]"))

    phone = "+79990001315"

    enter_new_client = fn ->
      render_change(element(view, @editor), %{
        "customer_query" => phone,
        "_target" => ["customer_query"]
      })

      render_click(element(view, "#series-customer-results-create"))
    end

    enter_new_client.()

    render_change(element(view, @editor), %{
      "client" => %{"first_name" => "Анна", "last_name" => "Иванова"}
    })

    render_click(element(view, "#group-series-form button[phx-click=customer-keep]"))

    enter_new_client.()

    duplicate = %{
      "first_name" => " АННА ",
      "last_name" => " Иванова ",
      "phone" => "+7 (999) 000-13-15"
    }

    render_change(element(view, @editor), %{"client" => duplicate})
    render_click(element(view, "#group-series-form button[phx-click=customer-keep]"))

    assert has_element?(
             view,
             "#series-client-phone-error",
             "Клиент с таким номером уже существует."
           )

    values = %{
      "first" => to_string(studio.day),
      "rows" => %{"1" => interval(trainer, studio.space_id)}
    }

    render_submit(element(view, @editor), Map.put(values, "client", duplicate))

    assert has_element?(
             view,
             "#series-client-phone-error",
             "Клиент с таким номером уже существует."
           )

    assert {:ok, []} = Groups.schedules(studio.owner.id, studio.org.id, studio.branch.id)

    different = Map.put(duplicate, "first_name", "Елена")
    render_submit(element(view, @editor), Map.put(values, "client", different))

    assert has_element?(view, "ritmica-toast", "Клиент с таким номером уже существует.")
    assert {:ok, []} = Groups.schedules(studio.owner.id, studio.org.id, studio.branch.id)

    render_submit(
      element(view, @editor),
      Map.put(values, "client", Map.put(different, "phone", "+79990001316"))
    )

    assert {:ok, [summary]} = Groups.schedules(studio.owner.id, studio.org.id, studio.branch.id)

    assert {:ok, %{dates: [%{session: session, seats: 2}]}} =
             Groups.series(studio.owner.id, studio.org.id, studio.branch.id, summary.series.id)

    assert {:ok, %{participants: participants}} =
             Groups.session(studio.owner.id, studio.org.id, studio.branch.id, session.id)

    assert Enum.sort(Enum.map(participants, & &1.name)) == ["Анна Иванова", "Елена Иванова"]
  end

  test "weekly repetition from the journal copies the interval and saves both weekdays", ctx do
    %{studio: studio, trainer: trainer, base: base} = ctx
    next_day = Date.add(studio.day, 1)
    shift(studio, trainer, %{weekday: Date.day_of_week(next_day)})

    conn = staff_conn(studio.owner, "weekly-group-editor@example.test")
    journal = base <> "/journal?day=#{studio.day}&group_schedule=1"
    {:ok, view, _} = live(conn, journal)

    assert has_element?(view, "#group-schedule-dialog.schedule-editor-modal")
    render_click(element(view, "#group-schedule-repeat"))
    assert has_element?(view, "#group-period-end")

    values = %{
      "first" => to_string(studio.day),
      "last" => to_string(Date.add(studio.day, 7)),
      "rows" => %{"1" => interval(trainer, studio.space_id)}
    }

    render_change(element(view, @editor), values)

    render_click(
      element(view, "[phx-click=copy-day][phx-value-day='#{Date.day_of_week(next_day)}']")
    )

    assert has_element?(view, ~s(input[name="rows[2][space_id]"][value="#{studio.space_id}"]))
    render_submit(element(view, @editor), Map.put(values, "rows", %{}))

    assert dates(studio) == [studio.day, next_day, Date.add(studio.day, 7)]
  end

  test "turning off recurrence keeps the selected day's interval and ignores the former period",
       %{studio: studio, trainer: trainer, base: base} do
    next_day = Date.add(studio.day, 1)
    shift(studio, trainer, %{weekday: Date.day_of_week(next_day)})

    conn = staff_conn(studio.owner, "single-after-repeat@example.test")
    {:ok, view, _} = live(conn, base <> "/journal?day=#{studio.day}&group_schedule=1")

    render_click(element(view, "#group-schedule-repeat"))

    values = %{
      "first" => to_string(studio.day),
      "last" => to_string(Date.add(studio.day, 7)),
      "rows" => %{"1" => interval(trainer, studio.space_id)}
    }

    render_change(element(view, @editor), values)

    render_click(
      element(view, "[phx-click=copy-day][phx-value-day='#{Date.day_of_week(next_day)}']")
    )

    other_interval =
      Map.merge(interval(trainer, studio.space_id), %{"start" => "14:00", "end" => "14:45"})

    render_change(element(view, @editor), Map.put(values, "rows", %{"2" => other_interval}))

    render_click(
      element(view, "[phx-click=week][phx-value-day='#{Date.day_of_week(studio.day)}']")
    )

    render_click(element(view, "#group-schedule-repeat"))
    refute has_element?(view, "#group-period-end")

    shifted = %{
      "first" => to_string(next_day),
      "last" => to_string(Date.add(next_day, 14)),
      "rows" => %{"1" => interval(trainer, studio.space_id), "2" => other_interval}
    }

    render_change(element(view, @editor), shifted)
    refute has_element?(view, "#group-schedule-row-2")
    render_submit(element(view, @editor), shifted)

    assert {:ok, [%{series: series}]} =
             Groups.schedules(studio.owner.id, studio.org.id, studio.branch.id, %{}, :group)

    assert {:ok, %{dates: [%{session: occurrence}]}} =
             Groups.series(studio.owner.id, studio.org.id, studio.branch.id, series.id, :group)

    assert occurrence.starts_at == moment(studio, ~T[11:00:00], next_day)
  end

  test "an occurrence can change room and duration with an existing booking without changing its sibling",
       %{studio: studio, trainer: trainer, base: base} do
    attrs = Map.put(Ritmica.Spaces.default_attrs(), "name", "Зал 2")

    {:ok, _} =
      Organizations.update_branch(studio.owner.id, studio.org.id, studio.branch.id, %{
        address: "Тестовая улица, 1",
        spaces: [attrs]
      })

    {:ok, spaces} = Ritmica.Spaces.list_spaces(studio.owner.id, studio.org.id, studio.branch.id)
    space_id = Enum.find(spaces, &(&1.name == "Зал 2")).id

    assert {:ok, [id]} =
             Groups.create(
               studio.owner.id,
               studio.org.id,
               studio.branch.id,
               studio.service.id,
               %{
                 name: "Pilates",
                 sessions: [
                   session(studio, trainer, ~T[10:00:00], ~T[10:30:00]),
                   session(studio, trainer, ~T[11:30:00], ~T[12:00:00])
                 ]
               },
               "rooms-and-duration"
             )

    assert {:ok, %{dates: [%{session: first}, %{session: second}]}} =
             Groups.series(studio.owner.id, studio.org.id, studio.branch.id, id)

    assert {:ok, [booking_id]} =
             Bookings.book(studio.owner.id, studio.org.id, "room-booking", studio.customer.id, [
               %{branch_id: studio.branch.id, session_id: first.id}
             ])

    conn = staff_conn(studio.owner, "room-and-duration@example.test")

    {:ok, view, _} =
      live(
        conn,
        base <> "/groups?day=#{studio.day}&record=#{first.id}&record_kind=group&record_edit=1"
      )

    form = "#schedule-session-drawer form[phx-submit=save-schedule]"

    assert has_element?(
             view,
             ".schedule-session-footer button[type=submit][form='schedule-session-#{first.id}-schedule-form']",
             "Сохранить"
           )

    refute has_element?(view, form <> " button[type=submit]", "Сохранить")
    refute has_element?(view, form, "Предпросмотр")

    fields = %{
      "day" => to_string(studio.day),
      "time" => "10:00",
      "capacity" => "6",
      "space_id" => to_string(space_id)
    }

    assert has_element?(view, form <> ~s( input[name=end_time][value="10:30"]))

    assert has_element?(
             view,
             ~s(#schedule-session-drawer input[name=space_id])
           )

    render_submit(element(view, form), Map.put(fields, "end_time", "09:45"))
    assert has_element?(view, form <> " [role=alert]", "Проверьте дату, интервал")
    refute has_element?(view, "#schedule-session-drawer .schedule-session-service .work-hint")
    assert has_element?(view, form <> "[data-admin-editor][data-dirty]")
    assert has_element?(view, "#schedule-participant-visit-#{booking_id}[data-phx-link=patch]")

    assert has_element?(
             view,
             "#group-participant-#{booking_id} .table-entity-link[data-phx-link=redirect]"
           )

    render_submit(element(view, form), Map.put(fields, "end_time", "11:45"))

    assert has_element?(
             view,
             "#schedule-session-drawer [role=alert]",
             "Проверьте график и пересечения"
           )

    assert {:ok, %{dates: [%{session: ^first}, %{session: ^second}]}} =
             Groups.series(studio.owner.id, studio.org.id, studio.branch.id, id)

    render_submit(element(view, form), Map.put(fields, "end_time", "11:00"))
    assert has_element?(view, "#group-session-notice", "Расписание занятия обновлено.")

    assert {:ok, %{dates: [%{session: updated}, %{session: ^second}]}} =
             Groups.series(studio.owner.id, studio.org.id, studio.branch.id, id)

    assert updated.id == first.id
    assert updated.room == "Зал 2"
    assert updated.starts_at == first.starts_at
    assert updated.ends_at == moment(studio, ~T[11:00:00])
    assert updated.updated_at != first.updated_at

    assert {:ok, visit} = Visit.get(studio.owner.id, studio.org.id, booking_id)
    assert visit.session_id == first.id
    assert DateTime.compare(visit.ends_at, updated.ends_at) == :eq

    assert {:ok, occupancy} =
             Access.run(studio.owner.id, studio.org.id, :schedule, fn _ ->
               {:ok, Repo.get!(Occupancy, first.occupancy_id)}
             end)

    assert occupancy.ends_at == DateTime.add(updated.ends_at, first.buffer_after_minutes, :minute)
  end

  test "bulk space changes leave every appointment intact if one date conflicts",
       %{studio: studio, trainer: trainer} do
    attrs = Map.put(Ritmica.Spaces.default_attrs(), "name", "Второй зал")

    {:ok, _} =
      Organizations.update_branch(studio.owner.id, studio.org.id, studio.branch.id, %{
        address: "Тестовая улица, 1",
        spaces: [attrs]
      })

    {:ok, spaces} = Ritmica.Spaces.list_spaces(studio.owner.id, studio.org.id, studio.branch.id)
    other_space = Enum.find(spaces, &(&1.name == "Второй зал")).id
    other_trainer = performer(studio, "Second trainer")
    shift(studio, other_trainer)
    actor = studio.owner.id
    org = studio.org.id
    branch = studio.branch.id
    service = studio.service.id
    first = session(studio, trainer, ~T[10:00:00], ~T[10:30:00])
    second = session(studio, trainer, ~T[12:00:00], ~T[12:30:00])

    assert {:ok, [series]} =
             Groups.create(
               actor,
               org,
               branch,
               service,
               %{name: "Series", sessions: [first, second]},
               "space-original"
             )

    busy = session(studio, other_trainer, ~T[12:00:00], ~T[12:30:00])

    assert {:ok, [_]} =
             Groups.create(
               actor,
               org,
               branch,
               service,
               %{name: "Busy", sessions: [%{busy | space_id: other_space}]},
               "space-busy"
             )

    assert {:ok, %{dates: [%{session: one}, %{session: two}]}} =
             Groups.series(actor, org, branch, series)

    proposed = Enum.map([one, two], &%{&1 | space_id: other_space})

    assert {:ok, [%{error: nil}, %{error: message}]} =
             Groups.preview_existing_spaces(actor, org, branch, :group, proposed)

    assert message =~ "Второй зал занят"

    selections = Map.new(proposed, &{&1.id, Map.take(&1, [:space_id, :updated_at])})

    assert {:error, {:space, _}} =
             Groups.change_spaces(actor, org, branch, series, :group, selections, "space-change")

    assert {:ok, %{dates: [%{session: ^one}, %{session: ^two}]}} =
             Groups.series(actor, org, branch, series)

    corrected = Map.put(selections, two.id, %{space_id: two.space_id, updated_at: two.updated_at})

    assert {:ok, updated} =
             Groups.change_spaces(actor, org, branch, series, :group, corrected, "space-change")

    assert {:ok, ^updated} =
             Groups.change_spaces(actor, org, branch, series, :group, corrected, "space-change")

    assert {:ok, %{dates: [%{session: %{space_id: ^other_space}}, %{session: ^two}]}} =
             Groups.series(actor, org, branch, series)
  end

  defp session(studio, trainer, start, finish) do
    %{
      starts_at: moment(studio, start),
      ends_at: moment(studio, finish),
      performer_id: trainer.id,
      capacity: 6,
      space_id: studio.space_id
    }
  end

  defp interval(trainer, space_id) do
    %{
      "trainer" => to_string(trainer.id),
      "start" => "11:00",
      "end" => "11:45",
      "capacity" => "6",
      "space_id" => to_string(space_id)
    }
  end

  defp dates(studio) do
    assert {:ok, [%{series: series}]} =
             Groups.schedules(studio.owner.id, studio.org.id, studio.branch.id, %{}, :group)

    assert {:ok, %{dates: rows}} =
             Groups.series(studio.owner.id, studio.org.id, studio.branch.id, series.id, :group)

    Enum.map(rows, &Calendar.local_date(&1.session.starts_at, studio.branch))
  end
end
