defmodule Ritmica.Catalog.ServiceSpacesTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.{Catalog, Organizations}
  alias Ritmica.Catalog.{Assignments, Service}

  @endpoint RitmicaWeb.Endpoint

  test "each catalog group can roll back independently" do
    for disabled <- [:p, :a, :s] do
      enabled = [:a, :s, :p] -- [disabled]

      Ritmica.RelationRead.during(enabled, nil, fn ->
        refute Ritmica.RelationRead.enabled?(disabled)
        assert Enum.all?(enabled, &Ritmica.RelationRead.enabled?/1)
        refute Ritmica.RelationRead.enabled?(:c)
      end)

      assert Enum.all?([:a, :s, :p], &Ritmica.RelationRead.enabled?/1)
      refute Ritmica.RelationRead.enabled?(:c)
    end
  end

  for mode <- [[:a], [:s], [:a, :s]] do
    @mode mode
    test "last service, all, archive and editor errors in #{inspect(mode)}" do
      s = provisioned_studio("space-transition")
      b = s.branch.id
      observe = fn event -> send(self(), event.key) end

      Ritmica.RelationRead.during(@mode, observe, fn ->
        service = assign(s, s.service)
        [%{id: room}] = options(s)
        assert {:ok, _} = select(s, service, [b], %{b => []})
        assert [%{all_services: false, service_ids: []}] = options(s)

        if :s in @mode do
          assert_received {:spaces, :compatible_spaces}
          assert_received {:spaces, :explicit_services}
        else
          refute_received {:spaces, _}
        end

        save = fn attrs ->
          Organizations.update_branch(s.owner.id, s.org.id, b, %{
            "spaces" => [Map.put(attrs, "id", room)]
          })
        end

        assert {:ok, _} = select(s, service, [b], %{b => [room]})
        assert {:ok, _} = save.(%{"service_mode" => "all"})
        assert [%{all_services: true, service_ids: []}] = options(s)

        assert {:error, {:space, 0, changeset}} =
                 save.(%{"service_mode" => "selected", "service_ids" => []})

        assert changeset.errors[:service_ids]
        assert [%{all_services: true, service_ids: []}] = options(s)
        assert {:ok, _} = save.(%{"archived" => true})
        assert {:ok, %{options: rows}} = Catalog.service_space_options(s.owner.id, s.org.id, b)
        refute Map.has_key?(rows, b)
        assert {:error, {:invalid_field, :space_ids}} = select(s, service, [b], %{b => [room]})
      end)
    end
  end

  test "excluding one service from all-services keeps the other current services" do
    s = provisioned_studio("service-spaces-shared")
    branch = s.branch.id
    original = assign(s, s.service)
    remaining = create_service(s, "Remaining") |> then(&assign(s, &1))
    [%{id: space, all_services: true}] = options(s)

    assert {:ok, _} = select(s, original, [branch], %{branch => []})
    assert [%{id: ^space, all_services: false, service_ids: [id]}] = options(s)
    assert id == remaining.id

    later = create_service(s, "Later") |> then(&assign(s, &1))
    assert [%{all_services: false, service_ids: [^id]}] = options(s)
    assert {:ok, _} = select(s, later, [branch], %{branch => [space]})
    assert [%{all_services: false, service_ids: allowed}] = options(s)
    assert Enum.sort(allowed) == Enum.sort([id, later.id])

    assert {:ok, _} =
             Organizations.update_branch(s.owner.id, s.org.id, branch, %{
               "spaces" => [
                 %{"id" => space, "service_mode" => "selected", "service_ids" => [original.id]}
               ]
             })

    assert [%{all_services: false, service_ids: [service_id]}] = options(s)
    assert service_id == original.id

    assert {:ok, events} = Ritmica.Audit.list_for_organization(s.owner.id, s.org.id)

    assert Enum.any?(
             events,
             &(&1.action == "space.services_updated" and &1.subject_id == space and
                 &1.branch_id == branch)
           )
  end

  test "a space in another branch cannot be selected and a failed create is atomic" do
    s = provisioned_studio("service-spaces-scope")
    %{owner: actor, org: org, branch: branch} = s

    {:ok, other} =
      Organizations.create_branch(actor.id, org.id, %{
        name: "Other",
        time_zone: "UTC",
        spaces: [Ritmica.Spaces.default_attrs()]
      })

    assert [%{id: foreign}] = options(s, other.id)

    assert {:error, {:invalid_field, :space_ids}} =
             Catalog.save_branch_item(
               actor.id,
               org.id,
               branch.id,
               Service,
               nil,
               %{
                 "name" => "Foreign",
                 "duration_minutes" => 30,
                 "space_ids" => %{branch.id => [foreign]}
               },
               :new
             )

    assert {:ok, services} = Catalog.branch_service_definitions(actor.id, org.id, branch.id)
    refute Enum.any?(services, &(&1.name == "Foreign"))
    assert [%{all_services: true}] = options(s)

    assert {:error, :forbidden} =
             Assignments.replace(
               s.operator.id,
               org.id,
               :service,
               s.service.id,
               [branch.id],
               Repo.revision(s.service),
               nil,
               %{branch.id => []}
             )
  end

  test "copying a service inherits permitted spaces and leaves unrelated assignments alone" do
    capture_workplace_mail()
    s = provisioned_studio("service-spaces-copy")
    branch = s.branch.id
    original = assign(s, s.service)
    [%{id: space}] = options(s)

    assert {:ok, _} = select(s, original, [branch], %{branch => []})
    assert {:ok, _} = select(s, original, [branch], %{branch => [space]})
    [%{all_services: false}] = options(s)
    _ = create_service(s, "Unrelated") |> then(&assign(s, &1))

    conn = staff_conn(s.owner, "space-copy-owner@example.test")
    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/services")
    view |> element("#copy-service-#{original.id}") |> render_click()
    form_id = "#editor-service-copy-#{original.id}"
    assert has_element?(view, form_id <> " legend", "Пространства")
    view |> form(form_id, %{name: "Пилатес, копия"}) |> render_submit()

    assert {:ok, services} = Catalog.list_services(s.owner.id, s.org.id)
    copy = Enum.find(services, &(&1.name == "Пилатес, копия"))
    assert copy.category_id == original.category_id
    assert copy.duration_minutes == original.duration_minutes
    assert [%{id: ^space, all_services: false, service_ids: ids}] = options(s)
    assert Enum.sort(ids) == Enum.sort([original.id, copy.id])
  end

  defp options(s, branch_id \\ nil) do
    branch_id = branch_id || s.branch.id
    {:ok, %{options: options}} = Catalog.service_space_options(s.owner.id, s.org.id, branch_id)
    Map.fetch!(options, branch_id)
  end

  defp assign(s, service) do
    assert {:ok, assigned} = select(s, service, [s.branch.id], %{})
    assigned
  end

  defp select(s, service, branches, spaces) do
    Assignments.replace(
      s.owner.id,
      s.org.id,
      :service,
      service.id,
      branches,
      :any,
      nil,
      spaces
    )
  end

  defp create_service(s, name) do
    {:ok, service} =
      Catalog.create_service(s.owner.id, s.org.id, %{name: name, duration_minutes: 30})

    service
  end
end
