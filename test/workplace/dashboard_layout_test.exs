defmodule Ritmica.Reports.DashboardLayoutTest do
  use Ritmica.DataCase, async: true

  alias Ritmica.Organizations
  alias Ritmica.Reports.DashboardLayout

  test "owners save a personal order of visible widgets and shortcuts per organization" do
    operator = operator()
    s = business(operator, "dashboard-one")
    other = business(operator, "dashboard-two", s.owner)

    for org <- [s.org, other.org] do
      {:ok, _} = Organizations.set_blocks(operator.id, org.id, [:reports_and_payroll])
    end

    second_owner = account("Second owner")
    grant(s.owner, s.org, second_owner, :owner)
    defaults = DashboardLayout.default()
    layout = %{defaults | widgets: ~w(shortcuts statuses), shortcuts: ~w(team records)}

    assert {:ok, ^defaults} = DashboardLayout.read(s.owner.id, s.org.id)
    assert {:ok, ^layout} = DashboardLayout.save(s.owner.id, s.org.id, defaults, layout)
    assert {:ok, ^layout} = DashboardLayout.read(s.owner.id, s.org.id)
    assert {:ok, ^defaults} = DashboardLayout.read(s.owner.id, other.org.id)
    assert {:ok, ^defaults} = DashboardLayout.read(second_owner.id, s.org.id)

    assert {:error, {:layout_changed, ^layout}} =
             DashboardLayout.save(s.owner.id, s.org.id, defaults, %{
               defaults
               | widgets: ["metrics"]
             })

    for invalid <- [
          %{defaults | widgets: [], shortcuts: []},
          %{defaults | widgets: ["shortcuts"], shortcuts: []},
          %{defaults | widgets: ["statuses", "statuses"], shortcuts: []},
          %{defaults | widgets: ["metrics"], shortcuts: ["foreign-destination"]},
          %{defaults | compact_widgets: ["wrong"]}
        ] do
      assert {:error, _} = DashboardLayout.save(s.owner.id, s.org.id, layout, invalid)
    end

    assert {:ok, ^layout} = DashboardLayout.read(s.owner.id, s.org.id)
    assert {:ok, ^defaults} = DashboardLayout.save(s.owner.id, s.org.id, layout, defaults)
    assert {:ok, ^defaults} = DashboardLayout.read(s.owner.id, s.org.id)
  end

  test "saving rechecks role and enabled report module" do
    operator = operator()
    s = business(operator, "dashboard-access")
    manager = account("Manager")
    grant(s.owner, s.org, manager, :admin, [s.branch])
    {:ok, _} = Organizations.set_blocks(operator.id, s.org.id, [:reports_and_payroll])

    assert {:error, :forbidden} =
             DashboardLayout.save(
               manager.id,
               s.org.id,
               DashboardLayout.default(),
               DashboardLayout.default()
             )

    {:ok, _} = Organizations.set_blocks(operator.id, s.org.id, [])

    assert {:error, :block_disabled} =
             DashboardLayout.save(
               s.owner.id,
               s.org.id,
               DashboardLayout.default(),
               DashboardLayout.default()
             )
  end
end

defmodule RitmicaWeb.DashboardLayoutEditorTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]
  alias Ritmica.Reports.DashboardLayout

  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "cancel discards, save retains selected widgets and shortcut order, reset needs save" do
    operator = operator()
    s = business(operator, "dashboard-editor")
    {:ok, _} = Ritmica.Organizations.set_blocks(operator.id, s.org.id, [:reports_and_payroll])
    conn = staff_conn(s.owner, "dashboard-editor@example.test")
    path = RitmicaWeb.ReportsLive.path(s.org.id, :network_report, s.branch.id)
    {:ok, view, _} = live(conn, path)

    open = fn view -> render_click(element(view, "#today-layout-trigger")) end

    command = fn view, name ->
      render_click(element(view, "#today-layout-dialog [phx-click='#{name}']"))
    end

    toggle = fn view, kind, item ->
      render_click(element(view, "#today-layout-#{kind}-#{item} input[type='checkbox']"))
    end

    open.(view)
    toggle.(view, "widgets", "statuses")
    render_click(element(view, "#today-layout-dialog [data-group-close]"))
    assert {:ok, defaults} = DashboardLayout.read(s.owner.id, s.org.id)
    assert defaults == DashboardLayout.default()
    refute has_element?(view, "#today-layout-dialog")

    open.(view)
    toggle.(view, "widgets", "statuses")
    toggle.(view, "shortcuts", "team")

    render_hook(element(view, "#today-layout-order-shortcuts"), "drop", %{
      "kind" => "shortcuts",
      "item" => "team",
      "target" => "analytics"
    })

    render_click(element(view, "#today-layout-widgets-metrics [phx-click='width']"))

    render_hook(element(view, "#today-layout-order-widgets"), "drop", %{
      "kind" => "widgets",
      "item" => "branches",
      "target" => "metrics"
    })

    command.(view, "save")
    assert {:ok, saved} = DashboardLayout.read(s.owner.id, s.org.id)
    assert saved.widgets == ~w(branches metrics shortcuts)
    assert "metrics" in saved.compact_widgets
    assert saved.shortcuts == ~w(records customers team analytics)

    {:ok, fresh, _} = live(conn, path)
    open.(fresh)
    refute has_element?(fresh, "#today-layout-widgets-statuses input:checked")
    command.(fresh, "reset")
    assert {:ok, ^saved} = DashboardLayout.read(s.owner.id, s.org.id)
    command.(fresh, "save")
    assert {:ok, ^defaults} = DashboardLayout.read(s.owner.id, s.org.id)
  end
end
