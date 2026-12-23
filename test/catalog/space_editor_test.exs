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
    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/locations")
    trigger = "#spaces-trigger-#{s.branch.id}"
    assert has_element?(view, trigger, "1 пространство")
    render_click(element(view, trigger))
    assert has_element?(view, "#branch-spaces-#{s.branch.id}")
    render_click(element(view, "#add-space"))
    [old, new] = keys(view)
    form_id = "#editor-spaces-#{s.branch.id}"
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

  test "my location links to an independent space list and allows archiving the last room" do
    s = provisioned_business("my-spaces")
    conn = staff_conn(s.owner, "my-spaces@example.test")
    base = "/panel/companies/#{s.org.id}/settings"
    target = base <> "/spaces?branch=#{s.branch.id}"
    {:ok, index, _} = live(conn, base <> "?branch=#{s.branch.id}")
    assert has_element?(index, ".studio-settings-card a[href='#{target}']", "Пространства")
    {:ok, profile, _} = live(conn, base <> "/locations?branch=#{s.branch.id}")
    refute has_element?(profile, "#add-space")
    assert has_element?(profile, "#branch-settings-tabs a[href='#{target}']")
    {:ok, view, _} = live(conn, target)
    assert has_element?(view, "header #branch-settings-tabs a[aria-current=page]", "Пространства")
    refute has_element?(view, "#editor-branch-#{s.branch.id}")
    [room] = keys(view)
    render_click(element(view, "#actions-#{room} [phx-click=archive]"))
    render_submit(form(view, "#editor-spaces-#{s.branch.id}"))
    assert {:ok, []} = Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)
    assert has_element?(view, "[phx-click=archive-list]")
    render_click(element(view, "#add-space"))

    render_submit(
      form(view, "#editor-spaces-#{s.branch.id}", %{
        "space" => %{List.last(keys(view)) => %{"name" => "Танцы"}}
      })
    )

    assert {:ok, [%{name: "Танцы"}]} = Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)
  end

  test "the list displays local closure intervals and omits unfinished drafts" do
    s = provisioned_business("space-hours")
    {:ok, [room]} = Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

    closures = [
      %{starts_at: "2035-02-13T08:30", ends_at: "2035-02-13T10:00"},
      %{starts_at: "2035-02-14T23:30", ends_at: "2035-02-15T01:15"}
    ]

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
               spaces: [%{id: room.id, closures: closures}]
             })

    conn = staff_conn(s.owner, "space-hours@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/settings/spaces?branch=#{s.branch.id}")

    [key] = keys(view)
    assert has_element?(view, ".space-row small", "Закрыто · 13.02.2035, 08:30–10:00")

    assert has_element?(
             view,
             ".space-row small",
             "Закрыто · 14.02.2035, 23:30 — 15.02.2035, 01:15"
           )

    refute has_element?(view, ".space-row", "2035-02")
    render_click(element(view, "#actions-#{key} [phx-click=close]"))
    assert has_element?(view, "#closure-#{key}-0[value='2035-02-13T08:30']")
    assert has_element?(view, "#closure-#{key}-2")
    assert length(Regex.scan(~r/Закрыто ·/, render(element(view, ".space-row")))) == 2
  end

  test "leaving the creation dialog discards all space drafts" do
    s = provisioned_business("discard-spaces")
    conn = staff_conn(s.owner, "discard-spaces@example.test")
    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/locations")
    render_click(element(view, "#add_branch-trigger"))
    render_click(element(view, "#add-space"))
    assert length(keys(view)) == 1
    render_click(element(view, "#branch-create-dialog [data-group-close]"))
    assert {:ok, [_]} = Organizations.list_branches(s.owner.id, s.org.id)
    render_click(element(view, "#add_branch-trigger"))
    assert keys(view) == []
  end

  defp keys(view) do
    Regex.scan(~r/data-space="([^"]+)"/, render(view), capture: :all_but_first) |> List.flatten()
  end
end
