defmodule Ritmica.UndoTest do
  use Ritmica.DataCase, async: false
  import Ecto.Query
  alias Ritmica.{Audit, Catalog, Undo}
  alias Ritmica.Catalog.Category
  alias Ritmica.Catalog.Service

  test "network service creation with branch links can be undone" do
    s = business(operator(), "undo-service-create")
    actor = s.owner.id
    {:ok, category} = Catalog.create_category(actor, s.org.id, %{name: "Yoga"})

    assert {:ok, %{value: service, token: token}} =
             Undo.run(actor, s.org.id, :service, nil, fn ->
               with {:ok, service} <-
                      Catalog.create_service(actor, s.org.id, %{
                        name: "Class",
                        category_id: category.id,
                        duration_minutes: 60,
                        price_min_minor: 1_000
                      }) do
                 {1, _} =
                   Repo.insert_all("service_branches", [
                     %{organization_id: s.org.id, service_id: service.id, branch_id: s.branch.id}
                   ])

                 {:ok, service}
               end
             end)

    assert is_binary(token)
    assert {:ok, :undone} = Undo.apply(actor, token)
    refute Repo.get(Service, service.id)
    refute Repo.exists?(from(a in "service_branches", where: a.service_id == ^service.id))
  end

  test "service edit restores its definition while preserving branch assignments" do
    s = business(operator(), "undo-service-edit")
    actor = s.owner.id
    {:ok, category} = Catalog.create_category(actor, s.org.id, %{name: "Yoga"})

    {:ok, service} =
      Catalog.create_service(actor, s.org.id, %{
        name: "Class",
        category_id: category.id,
        duration_minutes: 60,
        price_min_minor: 1_000
      })

    Repo.insert_all("service_branches", [
      %{organization_id: s.org.id, service_id: service.id, branch_id: s.branch.id}
    ])

    assert {:ok, %{token: token}} =
             Undo.run(actor, s.org.id, :service, service.id, fn ->
               Catalog.update_service(actor, s.org.id, service.id, %{name: "New class"})
             end)

    assert {:ok, :undone} = Undo.apply(actor, token)
    assert Repo.reload!(service).name == "Class"
    assert Repo.exists?(from(a in "service_branches", where: a.service_id == ^service.id))
  end

  test "service edit that changes branch assignments saves without an undo receipt" do
    s = business(operator(), "undo-service-composite")
    actor = s.owner.id
    {:ok, category} = Catalog.create_category(actor, s.org.id, %{name: "Yoga"})

    {:ok, service} =
      Catalog.create_service(actor, s.org.id, %{
        name: "Class",
        category_id: category.id,
        duration_minutes: 60
      })

    assert {:ok, %{value: updated, token: nil}} =
             Undo.run(actor, s.org.id, :service, service.id, fn ->
               with {:ok, updated} <-
                      Catalog.update_service(actor, s.org.id, service.id, %{name: "New class"}) do
                 Repo.insert_all("service_branches", [
                   %{organization_id: s.org.id, service_id: service.id, branch_id: s.branch.id}
                 ])

                 {:ok, updated}
               end
             end)

    assert updated.name == "New class"
    assert Repo.reload!(service).name == "New class"
  end

  test "service creation undo refuses a later soft reference" do
    s = business(operator(), "undo-service-reference")
    actor = s.owner.id
    {:ok, category} = Catalog.create_category(actor, s.org.id, %{name: "Yoga"})

    assert {:ok, %{value: service, token: token}} =
             Undo.run(actor, s.org.id, :service, nil, fn ->
               Catalog.create_service(actor, s.org.id, %{
                 name: "Class",
                 category_id: category.id,
                 duration_minutes: 60
               })
             end)

    Repo.insert!(%Ritmica.BenefitTypes.Type{
      organization_id: s.org.id,
      kind: :pass,
      name: "Pass",
      currency: "RUB",
      price_minor: 1_000,
      terms: %{"service_ids" => [service.id]}
    })

    assert {:error, :undo_has_dependencies} = Undo.apply(actor, token)
    assert Repo.get(Service, service.id)
  end

  test "category creation can be undone once by the original authorized actor" do
    platform = operator()
    s = business(platform, "undo-category")
    actor = s.owner.id

    assert {:ok, %{value: created, token: token}} =
             Undo.run(actor, s.org.id, :category, nil, fn ->
               Catalog.create_category(actor, s.org.id, %{name: "Yoga"})
             end)

    assert Repo.get(Category, created.id)
    assert {:error, :undo_unavailable} = Undo.apply(platform.id, token)
    assert {:ok, :undone} = Undo.apply(actor, token)
    refute Repo.get(Category, created.id)
    assert {:error, :undo_unavailable} = Undo.apply(actor, token)

    assert Repo.get_by(Audit,
             organization_id: s.org.id,
             action: "category.undo",
             subject_id: created.id
           )
  end

  test "category edit refuses undo after a later edit" do
    s = business(operator(), "undo-conflict")
    actor = s.owner.id
    {:ok, original} = Catalog.create_category(actor, s.org.id, %{name: "Yoga"})

    assert {:ok, %{token: token}} =
             Undo.run(actor, s.org.id, :category, original.id, fn ->
               Catalog.update_category(actor, s.org.id, original.id, %{name: "Pilates"})
             end)

    assert {:ok, _} = Catalog.update_category(actor, s.org.id, original.id, %{name: "Dance"})
    assert {:error, :undo_conflict} = Undo.apply(actor, token)
    assert Repo.get!(Category, original.id).name == "Dance"
  end

  test "category edit restores its previous value with an audit event" do
    s = business(operator(), "undo-edit")
    actor = s.owner.id
    {:ok, original} = Catalog.create_category(actor, s.org.id, %{name: "Yoga"})

    assert {:ok, %{token: token}} =
             Undo.run(actor, s.org.id, :category, original.id, fn ->
               Catalog.update_category(actor, s.org.id, original.id, %{name: "Pilates"})
             end)

    assert {:ok, :undone} = Undo.apply(actor, token)
    assert Repo.get!(Category, original.id).name == "Yoga"
  end

  test "new branch can be undone only while it has no dependent data" do
    s = business(operator(), "undo-new-branch")
    actor = s.owner.id

    assert {:ok, %{value: created, token: token}} =
             Undo.run(actor, s.org.id, :branch, nil, fn ->
               Ritmica.Organizations.create_branch(actor, s.org.id, %{
                 name: "Second",
                 time_zone: "Europe/Moscow"
               })
             end)

    assert {:ok, :undone} = Undo.apply(actor, token)
    refute Repo.get(Ritmica.Organizations.Branch, created.id)
  end

  test "branch edit restores prior settings" do
    s = business(operator(), "undo-branch-edit")
    actor = s.owner.id

    assert {:ok, %{token: token}} =
             Undo.run(actor, s.org.id, :branch, s.branch.id, fn ->
               Ritmica.Organizations.update_branch(actor, s.org.id, s.branch.id, %{
                 name: "Renamed"
               })
             end)

    assert {:ok, :undone} = Undo.apply(actor, token)
    assert Repo.reload!(s.branch).name == "Main"
  end

  test "owner can undo organization rename after unchanged revision" do
    s = business(operator(), "undo-org-name")
    actor = s.owner.id

    assert {:ok, %{token: token}} =
             Undo.run(actor, s.org.id, :organization_name, s.org.id, fn ->
               Ritmica.Organizations.update_name(actor, s.org.id, %{name: "New name"})
             end)

    assert {:ok, :undone} = Undo.apply(actor, token)
    assert Repo.reload!(s.org).name == "undo-org-name"
  end

  test "operator can undo a newly created branch" do
    platform = operator()
    s = business(platform, "undo-operator-branch")

    assert {:ok, %{value: branch, token: token}} =
             Undo.run(platform.id, s.org.id, :operator_branch, nil, fn ->
               Ritmica.Organizations.create_branch_for_operator(platform.id, s.org.id, %{
                 name: "Third",
                 time_zone: "Europe/Moscow"
               })
             end)

    assert {:error, :undo_unavailable} = Undo.apply(s.owner.id, token)
    assert {:ok, :undone} = Undo.apply(platform.id, token)
    refute Repo.get(Ritmica.Organizations.Branch, branch.id)
  end

  test "branch creation undo refuses a branch referenced by a category" do
    s = business(operator(), "undo-branch-dependency")
    actor = s.owner.id

    assert {:ok, %{value: branch, token: token}} =
             Undo.run(actor, s.org.id, :branch, nil, fn ->
               Ritmica.Organizations.create_branch(actor, s.org.id, %{
                 name: "Second",
                 time_zone: "Europe/Moscow"
               })
             end)

    {:ok, category} = Catalog.create_category(actor, s.org.id, %{name: "Yoga"})
    category |> Ecto.Changeset.change(branch_ids: [branch.id]) |> Repo.update!()

    assert {:error, :undo_has_dependencies} = Undo.apply(actor, token)
    assert Repo.get(Ritmica.Organizations.Branch, branch.id)
  end
end
