defmodule Ritmica.Reports.BranchOverviewLayoutTest do
  use Ritmica.DataCase, async: true

  alias Ritmica.Reports.BranchOverviewLayout, as: Layout

  test "saves order and visibility separately for each viewer and authorized branch" do
    op = operator()
    s = business(op, "overview-layout")
    other_org = business(op, "overview-layout-other", s.owner)

    {:ok, second} =
      Ritmica.Organizations.create_branch(s.owner.id, s.org.id, %{
        name: "West",
        time_zone: "Europe/Moscow"
      })

    manager = account("Administrator")
    grant(s.owner, s.org, manager, :admin, [s.branch])
    defaults = Layout.default()
    personal = %{widgets: ~w(waitlist visits)}

    assert {:ok, ^personal} = Layout.save(manager.id, s.org.id, s.branch.id, defaults, personal)
    assert {:ok, ^personal} = Layout.read(manager.id, s.org.id, s.branch.id)
    assert {:ok, ^defaults} = Layout.read(s.owner.id, s.org.id, s.branch.id)
    assert {:ok, ^defaults} = Layout.read(s.owner.id, s.org.id, second.id)
    assert {:error, _} = Layout.read(manager.id, s.org.id, second.id)
    assert {:error, _} = Layout.save(manager.id, s.org.id, second.id, defaults, personal)
    assert {:error, _} = Layout.read(s.owner.id, s.org.id, other_org.branch.id)

    assert {:error, {:layout_changed, ^personal}} =
             Layout.save(manager.id, s.org.id, s.branch.id, defaults, %{widgets: ["metrics"]})

    for widgets <- [[], ~w(visits visits), ["unknown"]] do
      assert {:error, _} =
               Layout.save(manager.id, s.org.id, s.branch.id, personal, %{widgets: widgets})
    end

    performer = account("Trainer")
    grant(s.owner, s.org, performer, :performer, [s.branch])
    assert {:error, :forbidden} = Layout.read(performer.id, s.org.id, s.branch.id)
    {:ok, _} = Ritmica.Identity.revoke_member(s.owner.id, s.org.id, manager.id)

    assert {:error, :forbidden} =
             Layout.save(manager.id, s.org.id, s.branch.id, personal, defaults)
  end
end

defmodule RitmicaWeb.BranchOverviewLayoutEditorTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "branch editor saves the selected sections without offering network actions or disabled modules" do
    op = operator()
    s = business(op, "overview-editor")
    {:ok, _} = Ritmica.Organizations.set_blocks(op.id, s.org.id, [])
    conn = staff_conn(s.owner, "overview-editor@example.test")
    path = RitmicaWeb.DayOverviewNavigation.path(s.org.id, s.branch.id)
    {:ok, view, _} = live(conn, path)
    id = "#branch-day-layout-#{s.branch.id}"
    assert has_element?(view, "#day-metrics")
    render_click(element(view, id <> "-trigger"))
    refute has_element?(view, id <> "-widgets-groups")
    refute has_element?(view, id <> "-order-shortcuts")
    refute has_element?(view, id <> "-dialog [phx-click=width]")
    render_click(element(view, id <> "-widgets-metrics input[type=checkbox]"))
    render_click(element(view, id <> "-dialog [phx-click=save]"))
    {:ok, view, _} = live(conn, path)
    refute has_element?(view, "#day-metrics")
    assert has_element?(view, "#day-visits")
    render_click(element(view, id <> "-trigger"))
    render_click(element(view, id <> "-dialog [phx-click=reset]"))
    render_click(element(view, id <> "-dialog [phx-click=save]"))
    assert has_element?(view, "#day-metrics")
  end
end
