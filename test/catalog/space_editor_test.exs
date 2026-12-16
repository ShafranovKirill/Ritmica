defmodule Ritmica.SpaceEditorTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]
  alias Ritmica.{Organizations, Spaces}
  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "the counter opens the same editor, preserves drafts on error and saves in displayed order" do
    s = provisioned_business("space-editor")
    conn = staff_conn(s.owner, "space-editor@example.test")
    {:ok, view, _} = live(conn, "/admin/organizations/#{s.org.id}/network/branches")
    trigger = "#spaces-trigger-#{s.branch.id}"
    assert has_element?(view, trigger, "1 пространство")
    render_click(element(view, trigger))
    assert has_element?(view, "#branch-spaces-#{s.branch.id}")
    render_click(element(view, "#add-space"))
    [old, new] = keys(view)
    form_id = "#editor-branch-#{s.branch.id}"
    params = %{"space" => %{old => %{"name" => "Танцы"}, new => %{"name" => "Танцы"}}}
    render_change(form(view, form_id, params))
    render_submit(form(view, form_id, params))
    assert has_element?(view, ".space-fields:not([hidden]) input[aria-invalid=true]")

    assert {:ok, [%{name: "Основной зал"}]} =
             Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

    render_change(form(view, form_id, put_in(params, ["space", new, "name"], "Йога")))
    render_click(element(view, "#actions-#{old} [phx-click=duplicate]"))
    [^old, ^new, copy] = keys(view)
    assert has_element?(view, "#name-#{copy}[value='Танцы (1)']")
    render_hook(element(view, "#space-order"), "move", %{"source" => copy, "target" => old})
    assert keys(view) == [copy, old, new]
    render_submit(form(view, form_id))
    assert has_element?(view, trigger, "3 пространства")
    assert {:ok, rows} = Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)
    assert Enum.map(rows, & &1.name) == ["Танцы (1)", "Танцы", "Йога"]
    render_click(element(view, trigger))
    assert has_element?(view, ".space-row", "Йога")
  end

  test "leaving the creation dialog discards all space drafts" do
    s = provisioned_business("discard-spaces")
    conn = staff_conn(s.owner, "discard-spaces@example.test")
    {:ok, view, _} = live(conn, "/admin/organizations/#{s.org.id}/network/branches")
    render_click(element(view, "#add_branch-trigger"))
    render_click(element(view, "#add-space"))
    assert length(keys(view)) == 2
    render_click(element(view, "#branch-create-dialog [data-group-close]"))
    assert {:ok, [_]} = Organizations.list_branches(s.owner.id, s.org.id)
    render_click(element(view, "#add_branch-trigger"))
    assert length(keys(view)) == 1
  end

  defp keys(view) do
    Regex.scan(~r/data-space="([^"]+)"/, render(view), capture: :all_but_first) |> List.flatten()
  end
end
