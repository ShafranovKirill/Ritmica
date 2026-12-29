defmodule RitmicaWeb.EntityNavigationTest do
  use ExUnit.Case, async: true
  alias RitmicaWeb.{EntityTrail, TableLinks}

  test "saving and closing a visit keep repeated filters and the parent position" do
    alias RitmicaWeb.DrawerPaths
    base = "/panel/companies/7/locations/3/groups?staff=1&staff=2&day=2026-12-29"

    params = %{
      "parent_kind" => "group",
      "parent_session" => "8",
      "parent_focus" => "list",
      "people_page" => "3",
      "people_sort" => "name",
      "record_focus" => "row",
      "visit_action" => "move"
    }

    saved = DrawerPaths.after_save(base, 42, params)
    assert String.starts_with?(saved, base <> "&")
    refute saved =~ "visit_action"
    query = URI.decode_query(URI.parse(saved).query)
    assert %{"record" => "42", "record_kind" => "visit", "record_focus" => "row"} = query
    back = DrawerPaths.after_save(base, nil, query)
    assert back == DrawerPaths.visit_return(base, params)
    assert String.starts_with?(back, base <> "&")

    assert %{
             "record" => "8",
             "record_kind" => "group",
             "record_focus" => "list",
             "people_page" => "3",
             "people_sort" => "name"
           } = URI.decode_query(URI.parse(back).query)

    assert DrawerPaths.after_save(base, nil, %{}) == base
    assert DrawerPaths.visit_return(base, %{params | "parent_kind" => "unknown"}) == base
  end

  test "navigation proofs survive the endpoint transition and cannot cross purposes" do
    alias RitmicaWeb.{Endpoint, NavigationProof}

    payload = {7, 3, []}
    previous = Phoenix.Token.encrypt(Endpoint, "entity parents v1", payload)
    assert {:ok, ^payload} = NavigationProof.open_parents(previous)
    assert {:error, _} = NavigationProof.open_filters(previous)

    filters = NavigationProof.seal_filters(7, %{day: 3})

    assert {:ok, {7, %{day: 3}}} =
             Phoenix.Token.decrypt(Endpoint, "schedule filters", filters, max_age: 86400)

    page = Phoenix.Token.sign(Endpoint, "registry page v1", payload)
    assert {:ok, ^payload} = NavigationProof.verify_page(page)
    assert {:error, _} = NavigationProof.verify_page(page <> "x")
  end

  @org %{
    id: 7,
    role: :owner,
    working_branches: [%{id: 3}],
    enabled_blocks: [:group_classes, :passes_and_gift_cards]
  }
  test "typed links cover note foreign keys and reject missing or out of scope targets" do
    assert Map.keys(TableLinks.types()) == Map.keys(Ritmica.Notes.target_fields())

    for {kind, field} <- Ritmica.Notes.target_fields() do
      assert field in Ritmica.Notes.Note.__schema__(:fields)
      assert TableLinks.link(@org, 3, kind, 3) =~ "/panel/companies/7/"
      refute TableLinks.link(@org, 3, kind, nil)
      refute TableLinks.link(@org, 4, kind, 4)
    end

    refute TableLinks.link(@org, 3, :unknown, 3)
  end

  test "bounded, private, actor and organization scoped return" do
    root =
      "/panel/companies/7/operations/clients?branch=3&client=5&q=private&token=secret&tab=products"

    params = Enum.reduce(1..12, %{}, fn _, p -> EntityTrail.push(1, 7, root, p) end)
    refute params["via"] =~ "private"

    for {actor, org, p} <- [
          {2, @org, params},
          {1, %{@org | id: 8}, params},
          {1, @org, %{"via" => "bad"}}
        ] do
      refute EntityTrail.pop(actor, org, p)
    end

    rest =
      Enum.reduce(1..5, params, fn _, p ->
        {:customer, url} = EntityTrail.pop(1, @org, p)
        q = URI.decode_query(URI.parse(url).query)
        assert q["q"] == "private"
        refute q["token"]
        q
      end)

    refute rest["via"]

    for url <- [
          "https://evil.invalid",
          String.replace(root, "/7/", "/9/"),
          String.replace(root, "branch=3", "branch=4"),
          root <> "#bad"
        ] do
      refute EntityTrail.pop(1, @org, EntityTrail.push(1, 7, url, %{}))
    end
  end

  test "legacy links are rebuilt, rejected outside the local namespace or when malformed" do
    alias RitmicaWeb.EntityDrawer
    path = "/panel/companies/7/locations/3/groups?record=12&record_kind=group"
    assert EntityDrawer.return_path(7, path <> "&body=private", :schedule) == path

    assert EntityDrawer.return_path(
             7,
             "/admin/organizations/7/branches/3/groups?record=12&record_kind=group",
             :schedule
           ) == path

    refute EntityDrawer.return_path(7, path, :customer)
    refute EntityDrawer.return_path(8, path, :schedule)
    refute EntityDrawer.return_path(7, path <> "&record_kind=other", :schedule)
    refute EntityDrawer.return_path(7, path <> "&day=%0D%0A", :schedule)
    refute EntityDrawer.return_path(7, "//remote.example/locations/3/groups?record=12", :schedule)

    assert EntityTrail.editor_parent(%{"from_card" => "1", "edit_branch" => "3"}) == %{
             "branch_info" => 3
           }

    assert EntityTrail.editor_parent(%{"from_card" => "1", "service" => "4"}) == %{
             "service_info" => 4
           }

    assert EntityTrail.editor_parent(%{"from_card" => "1", "service" => "//remote"}) == %{}
    params = EntityTrail.push(1, 7, path, %{})
    newer = EntityTrail.push(1, 7, String.replace(path, "/3/", "/9/"), params)
    assert EntityTrail.pop(1, @org, newer) == {:schedule, path}
  end
end
