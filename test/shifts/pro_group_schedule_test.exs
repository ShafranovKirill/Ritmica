defmodule Ritmica.ProGroupScheduleTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.{Bookings, Catalog, Organizations, Repo}
  alias Ritmica.Organizations.OwnerSetup
  alias Ritmica.Scheduling.{Groups, Session, Windows}

  @endpoint RitmicaWeb.Endpoint

  setup do
    capture_workplace_mail()
    s = provisioned_studio("pro-group-schedule")
    profile = Repo.get!(OwnerSetup, s.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
    )

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes, :online_booking])

    assert {:ok, _} =
             Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
               service_type: "group",
               capacity: 6
             })

    {:ok, [default]} = Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Тестовая улица, 1",
        spaces: [%{id: default.id, name: "Большой зал"}]
      })

    s = Map.put(s, :space_id, default.id)

    person = performer(s)
    shift(s, person)

    %{s: s, p: person, base: "/panel/companies/#{s.org.id}/locations/#{s.branch.id}"}
  end

  test "the unified journal opens the common editor with the clicked trainer and start, then displays the empty group",
       %{s: s, p: p, base: base} do
    conn = staff_conn(s.owner, "pro-journal-group@example.test")
    {:ok, view, _} = live(conn, base <> "/journal?day=#{s.day}")

    refute has_element?(view, ".journal-modes")
    refute has_element?(view, "#journal-actions, #journal-actions-menu, #journal-group-schedule")
    assert has_element?(view, ".journal-topline #journal-new-booking", "Добавить запись")
    assert has_element?(view, "#journal-staff-#{p.id}-#{s.day}-closure")
    assert has_element?(view, "#journal-slot-new-group")
    assert has_element?(view, "#work-sidebar-nav", "Групповые занятия")

    render_click(view, "calendar-new", %{
      "starts" => "#{s.day}T11:00:00",
      "staff_id" => to_string(p.id),
      "kind" => "group-schedule"
    })

    assert has_element?(view, ~s(#group-start-1[value="11:00"]))
    assert has_element?(view, ~s(input[name="rows[1][trainer]"][value="#{p.id}"][checked]))

    render_submit(element(view, "#group-series-form"), %{
      "service" => to_string(s.service.id),
      "first" => to_string(s.day),
      "last" => to_string(s.day),
      "rows" => %{
        "1" => %{
          "start" => "11:00",
          "end" => "11:45",
          "trainer" => to_string(p.id),
          "capacity" => "6",
          "space_id" => to_string(s.space_id)
        }
      }
    })

    assert_patch(view, base <> "/journal?day=#{s.day}&view=day")
    assert render(view) =~ "Создано занятий: 1"

    group = group_event(view)
    assert group["extendedProps"]["groupEmpty"]
    assert group["extendedProps"]["label"] == "0 из 6"
    render_hook(view, "calendar-booking-details", %{"id" => group["id"]})
    assert_reply(view, %{ok: true, booked: 0, capacity: 6, participants: []})
    render_hook(view, "calendar-booking-details", %{"id" => "group-0"})
    assert_reply(view, %{ok: false})

    session_id = group["id"] |> String.replace_prefix("group-", "") |> String.to_integer()

    assert {:ok, [_]} =
             Bookings.book(s.owner.id, s.org.id, "pro-journal-book", s.customer.id, [
               %{branch_id: s.branch.id, session_id: session_id}
             ])

    {:ok, updated, _} = live(conn, base <> "/journal?day=#{s.day}")
    assert group_event(updated)["extendedProps"]["groupEmpty"] == false
    assert group_event(updated)["extendedProps"]["label"] == "1 из 6"
    render_hook(updated, "calendar-booking-details", %{"id" => group["id"]})
    assert_reply(updated, %{ok: true, booked: 1, participants: [participant]})
    assert participant == %{name: s.customer.name, seats: 1, label: "Ожидается"}

    {:ok, card, _} = live(conn, base <> "/groups?session=#{session_id}&day=#{s.day}")
    assert has_element?(card, "#group-session-edit-schedule")
    refute has_element?(card, ".schedule-overview", "Пространство")

    {:ok, list, _} = live(conn, base <> "/groups?day=#{s.day}")
    assert has_element?(list, "#group-schedule-list")
    refute has_element?(list, "td.schedule-room")
    assert has_element?(list, "td", "11:00–11:45")
    assert has_element?(list, "td", p.name)

    assert has_element?(
             list,
             "#sidebar-journal-calendar[data-navigation=patch][data-journal='#{base}/groups'][data-day='#{s.day}']"
           )

    assert has_element?(list, "#journal-date-calendar ritmica-calendar[data-day='#{s.day}']")

    list
    |> form("#group-schedule-filters form", %{"trainer_id" => to_string(p.id)})
    |> render_submit()

    filtered = assert_patch(list)
    assert filtered =~ "filters="

    list |> form("#group-search", search: "Нет совпадения") |> render_change()
    assert_patch(list)
    refute has_element?(list, "#group-schedule-list")
    assert has_element?(list, ".group-filter-summary", p.name)
    render_click(element(list, ".group-filter-summary button"))
    assert_patch(list)
    refute has_element?(list, ".group-filter-summary")
    assert has_element?(list, "#group-search-input[value='Нет совпадения']")

    list |> form("#group-schedule-filters form", trainer_id: to_string(p.id)) |> render_submit()
    assert_patch(list)
    assert has_element?(list, "#group-search-input[value='Нет совпадения']")
    list |> form("#group-search", search: "") |> render_change()
    assert has_element?(list, "#group-schedule-list")
    assert_patch(list)

    assert has_element?(list, ".group-filter-summary", p.name)
    render_click(element(list, ".journal-days [aria-label='Следующий день']"))
    assert assert_patch(list) =~ "/groups?day=#{Date.add(s.day, 1)}&filters="
    refute has_element?(list, "#group-schedule-list")
    assert has_element?(list, ".group-filter-summary", p.name)

    render_click(element(list, ".journal-days [aria-label='Предыдущий день']"))
    assert assert_patch(list) =~ "/groups?day=#{s.day}&filters="
    assert has_element?(list, "#group-schedule-list")
    today = DateTime.now!(s.branch.time_zone) |> DateTime.to_date()
    render_click(element(list, ".journal-days a", "Сегодня"))
    assert assert_patch(list) =~ "/groups?day=#{today}&filters="
    refute has_element?(list, "[data-journal-today]")

    {:ok, default_list, _} = live(conn, base <> "/groups")

    assert has_element?(
             default_list,
             "#journal-date-calendar ritmica-calendar[data-day='#{today}']"
           )

    refute has_element?(default_list, ".journal-days", "Все даты")
  end

  test "multiple occurrences and selected customers are created atomically in the studio schema",
       %{s: s, p: p} do
    second = Date.add(s.day, 7)
    other = add_space(s, "Кабинет Б")

    attrs = %{
      name: "Пилатес утром",
      comment: "Инвентарь уже в зале",
      sessions: [
        %{
          starts_at: moment(s, ~T[10:00:00]),
          performer_id: p.id,
          capacity: 4,
          space_id: s.space_id
        },
        %{
          starts_at: moment(s, ~T[10:00:00], second),
          ends_at: moment(s, ~T[10:45:00], second),
          performer_id: p.id,
          capacity: 5,
          space_id: other.id
        }
      ],
      customers: [s.customer.id, 9_999_999]
    }

    assert {:error, {:participants, _}} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs, "schedule")

    assert {:ok, []} = Groups.schedules(s.owner.id, s.org.id, s.branch.id)

    attrs = %{attrs | customers: [s.customer.id]}

    assert {:ok, [id]} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs, "schedule")

    assert {:ok, [^id]} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs, "schedule")

    assert {:ok, %{series: series, dates: dates}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, id)

    assert series.comment == attrs.comment

    assert [
             %{session: %Session{room: "Большой зал"}, seats: 1},
             %{session: %Session{room: "Кабинет Б"} = b, seats: 1}
           ] = dates

    assert DateTime.diff(b.ends_at, b.starts_at, :minute) == 45

    assert {:error, {:unavailable, _}} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs, "duplicate")

    assert {:ok, [matched]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{
               space_id: other.id,
               trainer: p.name,
               customer: "8 999 123-45-67"
             })

    assert matched.series.id == id
    assert matched.count == 2

    for term <- [
          s.customer.name,
          "+7 (999) 123-45-67",
          "89991234567",
          "9991234567",
          "123-45",
          String.upcase(s.service.name)
        ] do
      assert {:ok, [%{series: %{id: ^id}}]} =
               Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{search: term})
    end

    assert {:ok, []} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{
               search: s.service.name,
               trainer_id: 9_223_372_036_854_775_807
             })

    assert {:ok, []} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{day: s.day, space_id: other.id})

    assert {:ok, [%{count: 2}]} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{day: second, trainer_id: p.id})

    assert {:error, :invalid_filters} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{day: second, trainer_id: -1})

    assert {:ok, []} =
             Groups.schedules(s.owner.id, s.org.id, s.branch.id, %{customer: "missing"})

    admin = account("Admin without contacts")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    assert {:ok, []} =
             Groups.schedules(admin.id, s.org.id, s.branch.id, %{search: "8 (999) 123-45-67"})

    assert {:ok, []} =
             Groups.schedules(admin.id, s.org.id, s.branch.id, %{customer: "79991234567"})

    assert {:ok, [_]} =
             Groups.schedules(admin.id, s.org.id, s.branch.id, %{customer: s.customer.name})

    {:ok, details} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)
    assert details.protected?

    assert {:error, :series_protected} =
             Groups.edit(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               s.service.id,
               attrs,
               details.revision,
               "edit-protected"
             )

    assert {:error, :series_protected} =
             Groups.delete(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               details.revision,
               "delete-protected"
             )
  end

  test "series editor keeps booked dates, refuses shortening and rejects stale free dates", %{
    s: s,
    p: p,
    base: base
  } do
    days = Enum.map([0, 7, 14], &Date.add(s.day, &1))

    specs =
      for day <- days,
          do: %{
            starts_at: moment(s, ~T[10:00:00], day),
            performer_id: p.id,
            capacity: 4,
            space_id: s.space_id
          }

    attrs = %{name: "Утро", comment: "Зал", sessions: specs}

    assert {:ok, [id]} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs, "mixed-series")

    read = fn -> Groups.series(s.owner.id, s.org.id, s.branch.id, id) end
    {:ok, %{dates: [%{session: booked} | _]}} = read.()

    book = fn slot ->
      Bookings.book(s.owner.id, s.org.id, "book-#{slot.id}", s.customer.id, [
        %{branch_id: s.branch.id, session_id: slot.id}
      ])
    end

    assert {:ok, [_]} = book.(booked)

    conn = staff_conn(s.owner, "mixed-series@example.test")
    {:ok, view, _} = live(conn, base <> "/groups?day=#{s.day}")
    render_click(element(view, "#group-series-open-#{id}"))
    render_click(element(view, "#group-series-tab-settings"))
    assert has_element?(view, "#schedule-edit-scope", "Свободные занятия: 2 · Без изменений: 1")
    assert has_element?(view, ~s(#group-period-start[value="#{Enum.at(days, 1)}"]))
    refute has_element?(view, "#group-series-services")
    render_submit(element(view, "#group-series-form"), %{"last" => to_string(Enum.at(days, 1))})
    assert has_element?(view, "#group-schedule-error", "Сохраните все даты")
    assert {:ok, %{dates: [_, _, _]}} = read.()

    render_submit(element(view, "#group-series-form"), %{
      "last" => to_string(List.last(days)),
      "rows" => %{"1" => %{"start" => "11:00", "end" => "11:30"}}
    })

    assert render(view) =~ "Расписание обновлено."

    assert {:ok,
            %{
              series: %{name: "Утро", comment: "Зал"},
              dates: [%{session: ^booked, seats: 1}, %{session: free}, %{session: other}]
            } = current} = read.()

    assert free.starts_at == moment(s, ~T[11:00:00], Enum.at(days, 1))
    assert other.starts_at == moment(s, ~T[11:00:00], List.last(days))
    assert {:ok, [_]} = book.(free)

    assert {:error, :stale_selection} =
             Groups.edit(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               s.service.id,
               Map.put(attrs, :editable_ids, current.editable_ids),
               current.revision,
               "stale-mixed"
             )

    assert {:ok, %{dates: [%{session: ^booked}, %{session: ^free, seats: 1}, %{session: ^other}]}} =
             read.()
  end

  test "a different time on an individual date survives a shared interval change",
       %{s: s, p: p, base: base} do
    specs =
      for {offset, time} <- [{0, ~T[10:00:00]}, {7, ~T[12:00:00]}, {14, ~T[10:00:00]}] do
        %{
          starts_at: moment(s, time, Date.add(s.day, offset)),
          performer_id: p.id,
          capacity: 4,
          space_id: s.space_id
        }
      end

    {:ok, [id]} =
      Groups.create(
        s.owner.id,
        s.org.id,
        s.branch.id,
        s.service.id,
        %{name: "Утро", sessions: specs},
        "series-custom-date"
      )

    read = fn -> Groups.series(s.owner.id, s.org.id, s.branch.id, id) end
    {:ok, %{dates: [_, %{session: exception}, _]}} = read.()
    conn = staff_conn(s.owner, "series-custom@example.test")
    {:ok, view, _} = live(conn, base <> "/groups?day=#{s.day}")
    render_click(element(view, "#group-edit-#{id}"))
    assert has_element?(view, "#schedule-edit-scope", "Без изменений: 1")

    render_submit(element(view, "#group-series-form"), %{
      "rows" => %{"1" => %{"start" => "11:00", "end" => "11:30"}}
    })

    assert {:ok, %{dates: [%{session: first}, %{session: ^exception}, %{session: last}]}} =
             read.()

    assert first.starts_at == moment(s, ~T[11:00:00])
    assert last.starts_at == moment(s, ~T[11:00:00], Date.add(s.day, 14))
  end

  test "extending the period keeps past and cancelled dates without filling a cancelled week", %{
    s: s,
    p: p,
    base: base
  } do
    specs =
      for offset <- [0, 7, 14, 21],
          do: %{
            starts_at: moment(s, ~T[10:00:00], Date.add(s.day, offset)),
            performer_id: p.id,
            capacity: 4,
            space_id: s.space_id
          }

    {:ok, [id]} =
      Groups.create(
        s.owner.id,
        s.org.id,
        s.branch.id,
        s.service.id,
        %{name: "Утро", sessions: specs},
        "series-history"
      )

    read = fn -> Groups.series(s.owner.id, s.org.id, s.branch.id, id) end
    {:ok, %{dates: [%{session: first}, _, %{session: third}, _]}} = read.()

    Ritmica.OrganizationStorage.run(s.org.id, fn ->
      Repo.update!(
        Ecto.Changeset.change(first,
          starts_at: DateTime.add(first.starts_at, -14, :day),
          ends_at: DateTime.add(first.ends_at, -14, :day)
        )
      )

      Repo.update!(Ecto.Changeset.change(third, cancelled_at: DateTime.utc_now()))
      {:ok, :done}
    end)

    {:ok, %{dates: [%{session: past}, _, %{session: cancelled}, _]}} = read.()
    conn = staff_conn(s.owner, "series-history@example.test")
    {:ok, view, _} = live(conn, base <> "/groups?day=#{Date.add(s.day, 7)}&series=#{id}")
    render_click(element(view, "#group-session-#{past.id}"))
    assert has_element?(view, "#session-edit-reason", "уже началось")
    refute has_element?(view, "#schedule-edit-date")
    render_click(element(view, "#schedule-session-back"))
    render_click(element(view, "#group-series-tab-settings"))

    render_submit(element(view, "#group-series-form"), %{"last" => to_string(Date.add(s.day, 28))})

    assert render(view) =~ "Расписание обновлено."

    assert {:ok, %{dates: [%{session: ^past}, _, %{session: ^cancelled}, _, %{session: added}]}} =
             read.()

    assert added.starts_at == moment(s, ~T[10:00:00], Date.add(s.day, 28))
  end

  test "editing a series preserves existing breaks and copying uses one interval",
       %{s: s, p: p, base: base} do
    attrs = %{
      name: "Пилатес утром",
      comment: "Инвентарь уже в зале",
      sessions: [
        %{
          starts_at: moment(s, ~T[10:00:00]),
          performer_id: p.id,
          capacity: 4,
          space_id: s.space_id
        }
      ],
      breaks: [%{performer_id: p.id, day: s.day, start: ~T[11:00:00], end: ~T[11:30:00]}]
    }

    assert {:ok, [id]} =
             Groups.create(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               attrs,
               "create-with-break"
             )

    assert {:ok, details} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)
    refute details.protected?
    assert [%{starts_at: ~T[11:00:00], class_series_id: ^id}] = details.breaks

    conn = staff_conn(s.owner, "pro-group-edit-delete@example.test")
    {:ok, view, _} = live(conn, base <> "/groups?day=#{s.day}")

    refute has_element?(view, "#group-week-review")
    refute has_element?(view, "#group-schedule-list-sort")
    assert has_element?(view, "#group-filter-trainer [role=combobox]")
    assert has_element?(view, "#group-title", "Серии групповых занятий")
    assert has_element?(view, "#group-search input[type=search][name=search]")
    refute has_element?(view, "#group-schedule-filters input[name=search]")
    refute has_element?(view, "#group-history-#{id}")

    assert has_element?(
             view,
             "#group-dates-#{id} + #group-edit-#{id} + #group-copy-#{id} + #group-delete-#{id}"
           )

    render_click(element(view, "#group-dates-#{id}"))
    assert has_element?(view, "#group-series-tab-history")
    assert has_element?(view, "#group-series-tab-settings", "Изменить")
    render_click(element(view, "#group-schedule-dialog [data-group-close]"))
    direction = "#group-schedule-#{id} td[data-label='Направление']"
    assert has_element?(view, "#{direction} .schedule-list-title", s.service.name)
    assert has_element?(view, "#{direction} small", "Занятий: 1")
    refute has_element?(view, direction, attrs.name)
    refute has_element?(view, direction, "Movement")
    refute has_element?(view, direction, p.name)
    assert has_element?(view, "#group-schedule-#{id} .schedule-staff", p.name)
    assert has_element?(view, ".group-list-filters #group-filter-trigger + .journal-days")
    assert has_element?(view, ".group-list-filters > #group-create", "Добавить расписание")
    refute has_element?(view, ".admin-page-heading #group-create")

    render_click(element(view, "#group-create"))
    assert has_element?(view, "#group-schedule-dialog[data-return-focus='group-create']")
    render_click(element(view, "#group-schedule-dialog [data-group-close]"))

    render_click(element(view, "#group-copy-#{id}"))
    assert has_element?(view, "dialog#group-schedule-dialog.wide-editor")
    assert has_element?(view, ~s(input[name="rows[1][space_id]"][value="#{s.space_id}"]))
    assert has_element?(view, ~s(#group-start-1[value="10:00"]))
    refute has_element?(view, "#group-start-2")

    render_click(element(view, "#group-schedule-dialog [data-group-close]"))
    render_click(element(view, "#group-edit-#{id}"))
    assert has_element?(view, "#group-series-edit-dialog form button", "Сохранить")

    render_submit(element(view, "#group-series-form"), %{
      "rows" => %{
        "1" => %{"start" => "09:30", "end" => "10:00"},
        "2" => %{"start" => "11:30", "end" => "12:00"}
      }
    })

    assert render(view) =~ "Расписание обновлено."
    assert {:ok, updated} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)
    assert [%{session: revised}] = updated.dates
    assert revised.starts_at == moment(s, ~T[09:30:00])
    assert updated.breaks == details.breaks

    assert {:error, :stale_selection} =
             Groups.delete(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               details.revision,
               "stale-delete"
             )

    {:ok, view, _} = live(conn, base <> "/groups?day=#{s.day}")
    render_click(element(view, "#group-delete-#{id}"))
    assert has_element?(view, "#group-delete-dialog")
    render_submit(element(view, "#group-delete-dialog form"), %{"revision" => updated.revision})

    assert render(view) =~ "Расписание удалено."
    assert {:error, :not_found} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)

    assert {:ok, _} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs, "reopen-time")
  end

  test "space day keeps actual occupancy when a staff filter hides the group", %{
    s: s,
    p: p,
    base: base
  } do
    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        spaces: [%{id: s.space_id, mode: :shared, capacity: 6}]
      })

    other = add_space(s, "Кабинет Б")
    second = performer(s)
    shift(s, second)

    {:ok, [_]} =
      Groups.create(
        s.owner.id,
        s.org.id,
        s.branch.id,
        s.service.id,
        one_group(s, p, ~T[10:00:00]),
        "space-day"
      )

    conn = staff_conn(s.owner, "space-day@example.test")
    path = base <> "/journal?day=#{s.day}&grouping=spaces&color=space"
    {:ok, view, _} = live(conn, path)
    data = calendar_data(view)
    space = to_string(s.space_id)

    assert [
             %{
               "resourceId" => ^space,
               "extendedProps" => %{"performer_id" => performer, "spaceColor" => "#" <> _}
             }
           ] = data["events"]

    assert performer == p.id
    assert [%{"used" => 4, "capacity" => 6}] = data["spaceLoads"]
    assert Enum.map(data["resources"], & &1["title"]) == ["Большой зал", "Кабинет Б"]
    render_patch(view, path <> "&staff=#{second.id}&spaces=#{space},999999")
    filtered = calendar_data(view)
    assert filtered["view"] == "day"
    assert filtered["events"] == []
    assert filtered["spaceLoads"] == data["spaceLoads"]
    assert [%{"id" => ^space}] = filtered["resources"]

    render_change(element(view, "#journal-status-filter #journal-space-filter form"), %{
      "field" => "spaces",
      "ids" => [to_string(other.id)]
    })

    assert calendar_data(view)["spaceLoads"] == []

    refute has_element?(view, ".journal-topline [popovertarget=journal-space-filter]")
    render_click(element(view, "#journal-space-filter button", "Сбросить"))

    assert length(calendar_data(view)["resources"]) == 2
  end

  test "series actions and dates stay over the group list", %{s: s, p: p, base: base} do
    attrs = one_group(s, p, ~T[10:00:00])

    assert {:ok, [id]} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs, "modal-series")

    assert {:ok, %{dates: [%{session: session}]}} =
             Groups.series(s.owner.id, s.org.id, s.branch.id, id)

    conn = staff_conn(s.owner, "group-series-modal@example.test")
    path = base <> "/groups?day=#{s.day}"
    different = one_group(s, p, ~T[16:00:00])
    other_space = add_space(s, "Другой зал")

    different = %{
      different
      | sessions: Enum.map(different.sessions, &Map.put(&1, :space_id, other_space.id))
    }

    assert {:ok, [other]} =
             Groups.create(
               s.owner.id,
               s.org.id,
               s.branch.id,
               s.service.id,
               different,
               "another-series"
             )

    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#group-series-open-#{id}", s.service.name)
    assert has_element?(view, "#group-schedule-#{other}")

    view
    |> form("#group-schedule-filters form", %{"space_id" => to_string(s.space_id)})
    |> render_submit()

    filter_url = assert_patch(view)
    assert filter_url =~ "filters="
    refute has_element?(view, "#group-schedule-#{other}")
    render_click(element(view, "#group-series-open-#{id}"))
    assert assert_patch(view) =~ "series=#{id}"
    assert has_element?(view, "#group-schedule-list")
    assert has_element?(view, "#group-schedule-dialog .schedule-overview", "Большой зал")
    assert has_element?(view, "#group-schedule-dialog .schedule-dates-list time")
    render_click(element(view, "#group-series-tab-settings"))
    assert assert_patch(view) =~ "series_section=settings"
    assert has_element?(view, "#group-series-edit-dialog #group-series-form[data-admin-editor]")
    refute has_element?(view, "#group-schedule-dialog")

    render_click(element(view, "#group-series-edit-dialog [data-group-close]"))
    assert assert_patch(view) =~ "series=#{id}"
    assert has_element?(view, "#group-schedule-dialog .schedule-dates-list", "10:00–10:30")
    assert has_element?(view, "#group-schedule-dialog .schedule-dates-list", "0 из 4")
    refute has_element?(view, "#group-series-form")
    render_click(element(view, "#group-session-#{session.id}"))
    assert assert_patch(view) =~ "record=#{session.id}&record_kind=group"

    drawer = "#schedule-session-drawer[data-return-focus='group-session-#{session.id}']"
    assert has_element?(view, drawer <> " .schedule-drawer-summary", "10:00–10:30")
    assert has_element?(view, drawer <> " .schedule-drawer-summary", "Большой зал")
    render_click(element(view, drawer <> " [aria-label='Закрыть занятие']"))
    assert assert_patch(view) =~ "series=#{id}"

    assert has_element?(
             view,
             "#group-schedule-dialog[data-initial-focus='group-session-#{session.id}']"
           )

    assert has_element?(view, "#group-schedule-dialog #group-session-#{session.id}")

    render_click(element(view, "#group-series-tab-add"))
    assert assert_patch(view) =~ "series_section=add"
    assert has_element?(view, "#group-series-edit-dialog #group-series-form")
    assert has_element?(view, ".series-editor-heading h2", "Добавить даты")
    another_day = Date.add(s.day, 7)
    assert has_element?(view, ~s(#group-period-start[value="#{another_day}"]))
    assert has_element?(view, ".series-template")
    refute has_element?(view, "#group-trainer-1")
    render_submit(element(view, "#group-series-form"), %{"rows" => %{"1" => %{"trainer" => "0"}}})
    assert assert_patch(view) =~ "series=#{id}"

    assert has_element?(
             view,
             "#group-schedule-dialog .schedule-dates-list time",
             Calendar.strftime(another_day, "%d.%m.%Y")
           )

    assert {:ok, %{dates: [_, _]}} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)

    assert has_element?(
             view,
             "#group-schedule-dialog .table-order-disclosure #series-date-rows-sort"
           )

    render_click(element(view, "#group-schedule-dialog .schedule-date-filters a", "Есть места"))
    assert assert_patch(view) =~ "series_filter=available"

    assert has_element?(
             view,
             "#group-schedule-dialog .schedule-date-filters [aria-current=page]",
             "Есть места"
           )

    assert has_element?(view, "#group-session-#{session.id}")
    render_click(element(view, "#group-session-#{session.id}"))
    assert assert_patch(view) =~ "series_filter=available"
    render_click(element(view, "#schedule-session-back"))
    assert assert_patch(view) =~ "series_filter=available"

    assert has_element?(
             view,
             "#group-schedule-dialog .schedule-date-filters [aria-current=page]",
             "Есть места"
           )

    render_click(element(view, "#group-schedule-dialog [data-group-close]"))
    refute assert_patch(view) =~ "series="
    refute has_element?(view, "#group-schedule-dialog")
    assert has_element?(view, "input[name=space_id][value='#{s.space_id}']")
    refute has_element?(view, "#group-schedule-#{other}")

    reader = account("Group reader")
    grant(s.owner, s.org, reader, :admin, [s.branch])

    assert {:ok, :admin} =
             Ritmica.Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"groups" => true, "edit_groups" => false},
               :any
             )

    {:ok, readonly, _} =
      live(
        staff_conn(reader, "group-series-reader@example.test"),
        path <> "&series=#{id}&series_section=settings"
      )

    assert has_element?(
             readonly,
             "#group-schedule-dialog[data-return-focus='group-series-open-#{id}'] .schedule-dates-list"
           )

    assert has_element?(readonly, "#group-dates-#{id}")
    refute has_element?(readonly, "#group-series-form, #group-dates, #group-replacement")
  end

  test "a refresh leaves the edit draft based on its original revision", %{s: s, p: p, base: base} do
    attrs = one_group(s, p, ~T[10:00:00])

    assert {:ok, [id]} =
             Groups.create(s.owner.id, s.org.id, s.branch.id, s.service.id, attrs, "draft-series")

    assert {:ok, old} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)

    conn = staff_conn(s.owner, "pro-stale-series@example.test")
    {:ok, view, _} = live(conn, base <> "/groups?schedule=edit&source=#{id}&day=#{s.day}")

    assert {:ok, [^id]} =
             Groups.edit(
               s.owner.id,
               s.org.id,
               s.branch.id,
               id,
               s.service.id,
               Map.put(attrs, :comment, "Другая правка"),
               old.revision,
               "other-edit"
             )

    send(view.pid, :workplace_access_changed)
    render(view)
    render_submit(element(view, "#group-series-form"), %{})

    assert has_element?(view, "#group-schedule-error")
    assert {:ok, updated} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)
    assert updated.series.comment == "Другая правка"
  end

  for mode <- [:hidden, :phone] do
    @mode mode
    test "#{mode} series is protected from replacement and copying preserves booking mode", %{
      s: s,
      p: p,
      base: base
    } do
      attrs = one_group(s, p, ~T[10:00:00])

      assert {:ok, [id]} =
               Groups.create(
                 s.owner.id,
                 s.org.id,
                 s.branch.id,
                 s.service.id,
                 attrs,
                 "restricted-series"
               )

      assert {:ok, %{dates: [%{session: session}]}} =
               Groups.series(s.owner.id, s.org.id, s.branch.id, id)

      assert {:ok, _} =
               Groups.set_public_booking_mode(
                 s.owner.id,
                 s.org.id,
                 s.branch.id,
                 session.id,
                 @mode
               )

      assert {:ok, source} = Groups.series(s.owner.id, s.org.id, s.branch.id, id)

      assert {:error, :series_public_booking_protected} =
               Groups.edit(
                 s.owner.id,
                 s.org.id,
                 s.branch.id,
                 id,
                 s.service.id,
                 attrs,
                 source.revision,
                 "never-republish"
               )

      conn = staff_conn(s.owner, "pro-group-mode-#{@mode}@example.test")
      {:ok, edit, _} = live(conn, base <> "/groups?schedule=edit&source=#{id}&day=#{s.day}")
      assert render(edit) =~ "со скрытой записью или записью по телефону"

      assert has_element?(
               edit,
               "#group-series-edit-dialog .schedule-dates-list #group-session-#{session.id}"
             )

      render_click(element(edit, ".schedule-date-filters a", "Предстоящие"))

      assert has_element?(
               edit,
               "#group-series-edit-dialog .schedule-date-filters [aria-current=page]",
               "Предстоящие"
             )

      refute has_element?(edit, "#group-series-form")

      {:ok, copy, _} = live(conn, base <> "/groups?schedule=copy&source=#{id}&day=#{s.day}")
      other_week = Date.add(s.day, 7)

      render_submit(element(copy, "#group-series-form"), %{
        "first" => to_string(other_week),
        "last" => to_string(other_week)
      })

      assert render(copy) =~ "Расписание создано."
      assert {:ok, [new, _]} = Groups.schedules(s.owner.id, s.org.id, s.branch.id)
      assert new.series.id != id

      assert {:ok, %{dates: [%{session: cloned}]}} =
               Groups.series(s.owner.id, s.org.id, s.branch.id, new.series.id)

      assert cloned.public_booking_mode == @mode
    end
  end

  test "technical closures stay visible and editable in the unified journal", %{
    s: s,
    p: p,
    base: base
  } do
    closure = %{
      kind: :closed,
      performer_id: p.id,
      starts_at: moment(s, ~T[10:00:00]),
      ends_at: moment(s, ~T[10:30:00]),
      service_ids: nil
    }

    assert {:ok, preview} = Windows.preview(s.owner.id, s.org.id, s.branch.id, [closure])

    assert {:ok, [id]} =
             Windows.apply(s.owner.id, s.org.id, s.branch.id, [closure], preview, "close")

    conn = staff_conn(s.owner, "pro-journal-closure@example.test")
    {:ok, view, _} = live(conn, base <> "/journal?mode=windows&day=#{s.day}")

    refute has_element?(view, ".journal-modes")
    assert has_element?(view, "#journal-schedule-intervals summary", "Технические закрытия")

    assert has_element?(
             view,
             "#journal-schedule-intervals button[phx-click=window-remove][phx-value-id='#{id}']"
           )

    assert [%{"id" => "manual-" <> _}] = calendar_data(view)["manualWindows"]
    render_click(view, "window-existing", %{"id" => to_string(id)})
    assert has_element?(view, "#window-editor")
    assert has_element?(view, "#window-editor [phx-click=remove]")
  end

  test "a service link opens the editor with its service and saving navigates to the first occurrence",
       %{s: s, p: p, base: base} do
    conn = staff_conn(s.owner, "pro-journal-link@example.test")
    other_week = Date.add(s.day, 7)

    {:ok, view, _} =
      live(
        conn,
        base <>
          "/journal?mode=windows&window=1&kind=group&day=#{s.day}&group_service=#{s.service.id}"
      )

    assert has_element?(view, "#group-schedule-dialog")
    assert has_element?(view, "input[name=service][value='#{s.service.id}'][checked]")

    render_submit(element(view, "#group-series-form"), %{
      "first" => to_string(other_week),
      "last" => to_string(other_week),
      "rows" => %{
        "1" => %{
          "trainer" => to_string(p.id),
          "start" => "11:00",
          "end" => "12:00",
          "capacity" => "6"
        }
      }
    })

    assert_patch(view, base <> "/journal?day=#{other_week}&view=day")
    assert group_event(view)["extendedProps"]["label"] == "0 из 6"
  end

  defp add_space(s, name) do
    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Тестовая улица, 1",
        spaces: [Map.put(Ritmica.Spaces.default_attrs(), "name", name)]
      })

    {:ok, spaces} = Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)
    Enum.find(spaces, &(&1.name == name))
  end

  defp one_group(s, p, time) do
    %{
      name: "Пилатес утром",
      sessions: [
        %{starts_at: moment(s, time), performer_id: p.id, capacity: 4, space_id: s.space_id}
      ]
    }
  end

  defp group_event(view),
    do: Enum.find(calendar_data(view)["events"], &String.starts_with?(&1["id"], "group-"))

  defp calendar_data(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#journal-calendar")
    |> LazyHTML.attribute("data-calendar")
    |> List.first()
    |> Jason.decode!()
  end
end
