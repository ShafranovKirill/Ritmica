defmodule Ritmica.Browser.WorkplaceTest do
  use Ritmica.DataCase, async: false
  alias RitmicaWeb.{FinanceNavigation, GrowthNavigation}

  import Phoenix.ConnTest
  @endpoint RitmicaWeb.Endpoint
  @moduletag :browser
  @moduletag timeout: 90_000

  for kind <- [:group, :personal] do
    @kind kind
    test "#{kind} schedule and individual date editors in Chrome" do
      import Ritmica.SchedulingFixtures
      alias Ritmica.Organizations.OwnerSetup
      s = provisioned_studio("browser-#{@kind}")
      profile = Repo.get!(OwnerSetup, s.org.id)

      Repo.update!(
        Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
      )

      if @kind == :group do
        {:ok, _} =
          Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [
            :group_classes,
            :online_booking
          ])

        {:ok, _} =
          Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
            service_type: "group",
            capacity: 4
          })
      end

      trainer = performer(s)
      shift(s, trainer)
      {:ok, [room]} = Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

      rooms =
        if @kind == :group,
          do: [
            %{
              id: room.id,
              closures: [%{starts_at: "2035-02-13T08:30", ends_at: "2035-02-14T10:00"}]
            },
            %{name: "Йога"}
          ],
          else: [%{id: room.id, archived: true}]

      {:ok, _} =
        Ritmica.Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{spaces: rooms})

      specs =
        for hour <- [~T[10:00:00], ~T[12:00:00]] do
          %{
            starts_at: moment(s, hour),
            performer_id: trainer.id,
            capacity: if(@kind == :group, do: 4, else: 1),
            space_id: if(@kind == :group, do: room.id)
          }
        end

      {:ok, %{sessions: sessions}} =
        Ritmica.Scheduling.create_series(s.owner.id, s.org.id, s.branch.id, s.service.id, %{
          kind: @kind,
          name: "Pilates",
          sessions: specs
        })

      booked = Enum.max_by(sessions, & &1.starts_at, DateTime)

      {:ok, [_]} =
        Ritmica.Bookings.book(s.owner.id, s.org.id, "schedule-browser", s.customer.id, [
          %{branch_id: s.branch.id, session_id: booked.id}
        ])

      :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()
      path = RitmicaWeb.GroupNavigation.path(s.org.id, s.branch.id, %{"day" => s.day}, @kind)
      conn = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "browser-#{@kind}@example.test")
      cookie = get(conn, path).resp_cookies["_ritmica_work"].value

      {output, status} =
        System.cmd("node", ["test/browser/schedule_editors.mjs"],
          stderr_to_stdout: true,
          env: [
            {"COOKIE", cookie},
            {"SCHEDULE_PATH", path},
            {"WORK_SCHEDULE",
             "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/work-schedule"},
            {"KIND", to_string(@kind)},
            {"SETTINGS", RitmicaWeb.StudioNavigation.path(s.org.id, :settings_index, s.branch.id)}
          ]
        )

      assert status == 0, output
    end
  end

  test "header exposes sibling pages only when sidebar labels are unavailable" do
    s = Ritmica.SchedulingFixtures.studio("header-routes")

    {:ok, _} =
      Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [
        :reports_and_payroll,
        :payments,
        :group_classes,
        :online_booking,
        :passes_and_gift_cards
      ])

    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()
    company = RitmicaWeb.NetworkWorkspace.path(s.org.id, :overview, s.branch.id)
    categories = RitmicaWeb.StudioNavigation.path(s.org.id, "categories", s.branch.id)
    conn = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "header-routes@example.test")

    operator =
      Ritmica.WorkplaceFixtures.work_conn(s.operator, "header-admin@example.test", "operator")

    admin_cookie = get(operator, "/admin").resp_cookies["_ritmica_work"].value
    cookie = get(conn, company).resp_cookies["_ritmica_work"].value

    {output, status} =
      System.cmd("node", ["test/browser/header_routes.mjs"],
        stderr_to_stdout: true,
        env: [
          {"COOKIE", cookie},
          {"COMPANY", company},
          {"CATEGORIES", categories},
          {"ADMIN_COOKIE", admin_cookie},
          {"ADMIN_COMPANY", "/admin/companies/#{s.org.id}"}
        ]
      )

    assert status == 0, output
  end

  test "customer dialogs stay over their own list in Chrome" do
    s = Ritmica.SchedulingFixtures.studio("customer-lists-browser")
    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()
    network = RitmicaWeb.NetworkWorkspace.path(s.org.id, :customers, s.branch.id)
    clients = RitmicaWeb.OperationsNavigation.path(s.org.id, :clients, s.branch.id)
    conn = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "customer-browser@example.test")
    cookie = get(conn, network).resp_cookies["_ritmica_work"].value

    {output, status} =
      System.cmd("node", ["test/browser/customer_lists.mjs"],
        stderr_to_stdout: true,
        env: [{"COOKIE", cookie}, {"NETWORK", network}, {"CLIENTS", clients}]
      )

    assert status == 0, output
  end

  test "service sections preserve changes and reveal errors in Chrome" do
    import Ritmica.SchedulingFixtures
    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()

    for {layout, s} <- [
          {"tabs", studio("service-tabs-browser")},
          {"master", studio("service-master-browser", :master)},
          {"stacked", provisioned_studio("service-stack-browser")}
        ] do
      if layout == "stacked" do
        Repo.get!(Ritmica.Organizations.OwnerSetup, s.org.id)
        |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
        |> Repo.update!()
      end

      path = "/panel/companies/#{s.org.id}/network/services"
      conn = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "service-#{layout}@example.test")
      cookie = get(conn, path).resp_cookies["_ritmica_work"].value

      {output, status} =
        System.cmd("node", ["test/browser/service_sections.mjs"],
          stderr_to_stdout: true,
          env: [
            {"COOKIE", cookie},
            {"SERVICES", path},
            {"SERVICE", to_string(s.service.id)},
            {"LAYOUT", layout}
          ]
        )

      assert status == 0, output
    end
  end

  test "location errors and space cancellation keep context in Chrome" do
    import Ritmica.SchedulingFixtures
    alias Ritmica.{Bookings, Organizations}
    alias Ritmica.Organizations.OwnerSetup
    alias RitmicaWeb.{NetworkWorkspace, StudioNavigation}

    s = provisioned_studio("location-forms-browser")

    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Исходная улица, 4"
      })

    person = performer(s)
    shift(s, person)

    {:ok, _} =
      Bookings.book(s.owner.id, s.org.id, "existing-visit", s.customer.id, [
        selection(s, moment(s, ~T[12:00:00]), person)
      ])

    {:ok, before} =
      Ritmica.Scheduling.Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day)

    assert [_] = before
    {:ok, [original]} = Organizations.list_branches(s.owner.id, s.org.id)

    profile = Repo.get!(OwnerSetup, s.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
    )

    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()

    path = NetworkWorkspace.path(s.org.id, :branches, s.branch.id, %{"via" => "setup"})
    settings_path = StudioNavigation.path(s.org.id, "locations", s.branch.id)
    conn = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "location-forms-browser@example.test")
    cookie = get(conn, path).resp_cookies["_ritmica_work"].value

    {output, status} =
      System.cmd("node", ["test/browser/studio_location_forms.mjs"],
        stderr_to_stdout: true,
        env: [
          {"COOKIE", cookie},
          {"LOCATIONS", path},
          {"LOCATION_SETTINGS", settings_path},
          {"BRANCH_ID", to_string(s.branch.id)}
        ]
      )

    assert status == 0, output
    assert {:ok, branches} = Organizations.list_branches(s.owner.id, s.org.id)
    assert length(branches) == 2

    assert %{opening_hours: original.opening_hours, address: original.address} ==
             branches
             |> Enum.find(&(&1.id == s.branch.id))
             |> Map.take([:opening_hours, :address])

    assert {:ok, ^before} =
             Ritmica.Scheduling.Journal.list(s.owner.id, s.org.id, s.branch.id, s.day, :day)
  end

  @tag timeout: 180_000
  test "the sidebar is ready independently of the workplace bundle in Chrome" do
    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()

    operator =
      Ritmica.WorkplaceFixtures.work_conn(
        Ritmica.TestFixtures.operator(),
        "sidebar-startup@example.test",
        "operator"
      )

    response = get(operator, "/admin")
    assert html_response(response, 200) =~ ~s(id="ritmica-icon-panel-left")
    cookie = response.resp_cookies["_ritmica_work"].value

    {output, status} =
      System.cmd("node", ["test/browser/sidebar_startup.mjs"],
        stderr_to_stdout: true,
        env: [{"OPERATOR_COOKIE", cookie}]
      )

    assert status == 0, output
  end

  test "the sidebar and header skeletons follow the real layout in Chrome" do
    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()

    operator =
      Ritmica.WorkplaceFixtures.work_conn(
        Ritmica.TestFixtures.operator(),
        "sidebar-skeleton@example.test",
        "operator"
      )

    cookie = get(operator, "/admin").resp_cookies["_ritmica_work"].value

    studio = Ritmica.SchedulingFixtures.provisioned_studio("sidebar-startup-journal")
    profile = Repo.get!(Ritmica.Organizations.OwnerSetup, studio.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: studio.owner.id, setup_step: :complete)
    )

    journal_path =
      "/panel/companies/#{studio.org.id}/locations/#{studio.branch.id}/journal?day=2026-12-23"

    staff = Ritmica.WorkplaceFixtures.staff_conn(studio.owner, "sidebar-journal@example.test")
    journal = get(staff, journal_path)
    assert html_response(journal, 200) =~ ~s(data-startup-weeks="5")
    staff_cookie = journal.resp_cookies["_ritmica_work"].value

    {output, status} =
      System.cmd("node", ["test/browser/sidebar_skeleton.mjs"],
        stderr_to_stdout: true,
        env: [
          {"OPERATOR_COOKIE", cookie},
          {"STAFF_COOKIE", staff_cookie},
          {"JOURNAL_PATH", journal_path}
        ]
      )

    assert status == 0, output
  end

  test "owner opens CRM and loyalty drawers in Chrome" do
    s = Ritmica.SchedulingFixtures.provisioned_studio("browser")
    o = s.org.id
    b = s.branch.id
    email = "browser@example.test"
    password = Ritmica.Workplace.random_token()

    {:ok, _} =
      Ritmica.Organizations.set_blocks(s.operator.id, o, [
        :crm,
        :passes_and_gift_cards,
        :payments,
        :group_classes
      ])

    {:ok, _} = Ritmica.Workplace.provision_staff_password(s.owner.id, o, email, password)

    import Ritmica.SchedulingFixtures
    trainer = performer(s)
    shift(s, trainer)
    %{sessions: [session]} = series(s, trainer, [moment(s, ~T[10:00:00])])

    {:ok, participant} =
      Ritmica.Customers.create(s.owner.id, o, b, %{name: "Participant", phone: "+79991234568"})

    for n <- 1..30 do
      {:ok, _} = Ritmica.Customers.create(s.owner.id, o, b, %{name: "Дополнительный #{n}"})
    end

    {:ok, [id]} =
      Ritmica.Bookings.book(s.owner.id, o, "past-group", participant.id, [
        %{branch_id: b, session_id: session.id}
      ])

    Ritmica.OrganizationStorage.run(o, fn ->
      for item <- [session, Repo.get!(Ritmica.Scheduling.Booking, id)] do
        Repo.update!(
          Ecto.Changeset.change(item,
            starts_at: DateTime.add(item.starts_at, -10, :day),
            ends_at: DateTime.add(item.ends_at, -10, :day)
          )
        )
      end

      {:ok, :done}
    end)

    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()

    operator =
      Ritmica.WorkplaceFixtures.work_conn(s.operator, "browser-op@example.test", "operator")

    cookie = get(operator, "/admin").resp_cookies["_ritmica_work"].value

    {output, status} =
      System.cmd("node", ["test/browser/workplace.mjs"],
        stderr_to_stdout: true,
        env: [
          {"LOCATION", "/panel/companies/#{o}/locations/#{b}"},
          {"TEAM", "/panel/companies/#{o}/network/team?branch=#{b}"},
          {"DAY_CARDS", day_cards(s, trainer, session)},
          {"GROUP_PATH",
           "/journal?day=#{Date.add(s.day, -10)}&record=#{session.id}&record_kind=group"},
          {"OPERATOR_COOKIE", cookie},
          {"TEST_EMAIL", email},
          {"TEST_PASSWORD", password},
          {"LOYALTY", GrowthNavigation.path(o, :loyalty, b)},
          {"SEGMENTS", GrowthNavigation.path(o, :segments, b)},
          {"CUSTOMER", s.customer.name},
          {"NOTICES", RitmicaWeb.OperationsNavigation.path(o, :notifications, b)},
          {"CAMPAIGNS", GrowthNavigation.path(o, :campaigns, b)},
          {"CHECKOUT", FinanceNavigation.path(o, :checkout, b)},
          {"PASSES", FinanceNavigation.path(o, :passes, b)},
          {"CERTIFICATES", FinanceNavigation.path(o, :certificates, b)}
        ]
      )

    assert status == 0, output
  end

  defmodule CampaignTestTransport do
    def send(:sms, _), do: {:delivered, "test"}
  end

  test "campaign editor, results and client return in Chrome on desktop and mobile" do
    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()
    previous = Application.get_env(:ritmica, :notification_adapter)
    Application.put_env(:ritmica, :notification_adapter, CampaignTestTransport)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :notification_adapter, previous),
        else: Application.delete_env(:ritmica, :notification_adapter)
    end)

    s = Ritmica.SchedulingFixtures.provisioned_studio("browser-campaign")
    o = s.org.id
    a = s.owner.id
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, _} = Ritmica.CRM.save_segment(a, o, "Аудитория", %{"lifecycle" => "new"})
    {:ok, _} = Ritmica.Notifications.configure(a, o, :campaign, :sms, true)

    {:ok, _} =
      Ritmica.Customers.record_consent(a, o, s.customer.id, %{
        purpose: "marketing",
        policy_version: "1",
        granted: true
      })

    path = GrowthNavigation.path(o, :campaigns, s.branch.id)
    conn = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "campaign-browser@example.test")
    cookie = get(conn, path).resp_cookies["_ritmica_work"].value

    {output, status} =
      System.cmd("node", ["test/browser/campaigns.mjs"],
        stderr_to_stdout: true,
        env: [{"COOKIE", cookie}, {"CAMPAIGNS", path}]
      )

    assert status == 0, output
    assert {:ok, [_, _, _]} = Ritmica.Campaigns.list(a, o)
  end

  defp day_cards(s, trainer, session) do
    import Phoenix.LiveViewTest, only: [render_component: 2]

    {:ok, [org]} = Ritmica.Organizations.list_for_account(s.owner.id)

    row = %{
      id: session.id,
      starts_at: session.starts_at,
      customer_id: s.customer.id,
      customer: "Анна Соколова",
      service_id: s.service.id,
      service: String.duplicate("Индивидуальное занятие ", 3),
      performer_id: trainer.id,
      performer: "Мария",
      performer_name: "Мария",
      room: nil,
      course: "Пилатес",
      trainer_id: trainer.id,
      trainer: "Мария",
      booked: 2,
      capacity: 4
    }

    for rows <- [[row, %{row | id: row.id + 1}], []] do
      blocks = %{
        visits: {:ok, %{pending: rows, upcoming: rows}},
        groups: {:ok, rows},
        waitlist: {:ok, rows}
      }

      Enum.map_join(~w(visits groups waitlist), fn widget ->
        render_component(&RitmicaWeb.BranchDayCards.card/1,
          widget: widget,
          blocks: blocks,
          scope: %{s | org: org}
        )
      end)
    end
    |> Jason.encode!()
  end

  test "journal header keeps its tools aligned across sidebar and schedule modes" do
    import Ritmica.SchedulingFixtures
    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()

    for mode <- [:pro, :master] do
      s = provisioned_studio("journal-header-#{mode}", mode)

      Repo.get!(Ritmica.Organizations.OwnerSetup, s.org.id)
      |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
      |> Repo.update!()

      if mode == :pro do
        {:ok, _} =
          Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [
            :group_classes,
            :online_booking
          ])

        shift(s, performer(s, "Александра Константинопольская"))
      end

      path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"
      staff = Ritmica.WorkplaceFixtures.staff_conn(s.owner, "header-#{mode}@example.test")
      cookie = get(staff, path).resp_cookies["_ritmica_work"].value

      {output, status} =
        System.cmd("node", ["test/browser/journal_header.mjs"],
          stderr_to_stdout: true,
          env: [{"COOKIE", cookie}, {"JOURNAL", path}, {"MODE", to_string(mode)}]
        )

      assert status == 0, output
    end
  end
end
