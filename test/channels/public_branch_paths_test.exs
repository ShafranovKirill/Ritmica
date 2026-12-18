defmodule Ritmica.PublicBranchPathsTest do
  use Ritmica.DataCase, async: false

  import Plug.Conn, only: [put_req_header: 3]
  import Phoenix.ConnTest
  import Ritmica.SchedulingFixtures

  @endpoint RitmicaWeb.Endpoint

  test "root keeps branch choice, direct paths pin one branch, and closed paths stay known" do
    alias Ritmica.{Publication, SiteAddresses}

    studio = studio("branch-paths")
    public!(studio)
    trainer = performer(studio)
    assert {:ok, _} = Publication.save_draft(studio.owner.id, studio.org.id, %{})
    assert {:ok, _} = publish_site(studio.operator, studio.owner, studio.org)

    host = studio.org.slug <> "." <> SiteAddresses.public_domain()
    paths = SiteAddresses.branch_paths_for(studio.org.id)
    assert Enum.map(paths, & &1.branch_id) == [studio.branch.id]

    root = request(host, "/") |> json_response(200)
    assert root["data"]["preselection"]["branch_id"] == studio.branch.id

    second = add_branch(studio, "Downtown")
    offer(studio, trainer, second)

    assert {:ok, expanded} =
             Publication.save_draft(
               studio.owner.id,
               studio.org.id,
               %{"branch_ids" => [studio.branch.id, second.id]},
               1
             )

    assert {:ok, _} = Publication.mark_ready(studio.owner.id, studio.org.id, expanded.revision)

    assert {:ok, _} =
             Publication.publish(
               studio.operator.id,
               studio.org.id,
               expanded.revision,
               "branch-paths:expand"
             )

    paths = SiteAddresses.branch_paths_for(studio.org.id)
    assert Enum.map(paths, & &1.branch_id) == Enum.sort([studio.branch.id, second.id])

    root = request(host, "/") |> json_response(200)
    assert is_nil(root["data"]["preselection"]["branch_id"])

    branch_ids =
      root["data"]["catalog"]["offerings"]
      |> Enum.map(& &1["branch"]["id"])
      |> Enum.uniq()

    assert Enum.sort(branch_ids) == Enum.sort([studio.branch.id, second.id])

    path = hd(paths).path
    branch_id = hd(paths).branch_id
    direct = request(host, "/#{path}") |> json_response(200)
    assert direct["data"]["preselection"]["branch_id"] == branch_id
    assert direct["data"]["catalog"]["offerings"] != []

    other_branch = if branch_id == studio.branch.id, do: second.id, else: studio.branch.id

    mismatched =
      request(
        host,
        "/#{path}/availability?date=#{studio.day}&branch_id=#{other_branch}&service_id=#{studio.service.id}&performer_id=any"
      )

    assert json_response(mismatched, 422)["error"] == "invalid_selection"

    unknown = request(host, "/not-a-known-location")
    assert json_response(unknown, 404)["error"] == "not_found"

    assert {:ok, narrowed} =
             Publication.save_draft(
               studio.owner.id,
               studio.org.id,
               %{"branch_ids" => [studio.branch.id]},
               expanded.revision
             )

    assert {:ok, _} = Publication.mark_ready(studio.owner.id, studio.org.id, narrowed.revision)

    assert {:ok, _} =
             Publication.publish(
               studio.operator.id,
               studio.org.id,
               narrowed.revision,
               "branch-paths:narrow"
             )

    assert Enum.map(SiteAddresses.branch_paths_for(studio.org.id), & &1.branch_id) ==
             [studio.branch.id]

    closed_path = Enum.find(paths, &(&1.branch_id == second.id)).path
    closed_branch = request(host, "/#{closed_path}") |> json_response(404)
    assert closed_branch["error"] == "branch_closed"

    closed_with_alternative =
      build_conn()
      |> Map.put(:host, host)
      |> put_req_header("accept", "text/html")
      |> get("/#{closed_path}")

    assert html_response(closed_with_alternative, 200) =~ ~s(href="/" class="booking-button")
    assert html_response(closed_with_alternative, 200) =~ ~s(name="viewport")

    assert {:ok, _} = Publication.unpublish(studio.owner.id, studio.org.id)

    closed =
      build_conn()
      |> Map.put(:host, host)
      |> put_req_header("accept", "text/html")
      |> get("/#{closed_path}")

    assert html_response(closed, 200) =~ "не принимает новые записи"
    refute html_response(closed, 200) =~ "Выбрать другую локацию"

    assert {:error, :not_found} =
             SiteAddresses.resolve_branch_path(studio.org.id, "not-a-known-location")
  end

  test "panel is reserved for new location paths and old published links still work" do
    alias Ritmica.{Publication, Repo, SiteAddresses}

    refute SiteAddresses.branch_path_changeset("panel").valid?
    studio = studio("legacy-panel-path")
    public!(studio)
    performer(studio)
    assert {:ok, _} = Publication.save_draft(studio.owner.id, studio.org.id, %{})
    assert {:ok, _} = publish_site(studio.operator, studio.owner, studio.org)

    # Simulate an existing published location address valid before the new panel route.
    assert %{num_rows: 1} =
             Repo.query!(
               "UPDATE platform.organization_branch_paths SET path = 'panel' WHERE organization_id = $1 AND branch_id = $2",
               [studio.org.id, studio.branch.id]
             )

    assert SiteAddresses.branch_path(studio.org.id, studio.branch.id) == "panel"

    host = studio.org.slug <> "." <> SiteAddresses.public_domain()
    result = request(host, "/panel") |> json_response(200)
    assert result["data"]["preselection"]["branch_id"] == studio.branch.id
    assert response(request(host, "/panel/sign-in"), 404)
    assert response(request(host, "/_ritmica_public_location/panel"), 404)
  end

  defp request(host, path) do
    build_conn()
    |> Map.put(:host, host)
    |> get(path)
  end
end
