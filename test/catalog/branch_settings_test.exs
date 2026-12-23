defmodule Ritmica.Catalog.BranchSettingsTest do
  use Ritmica.DataCase, async: true

  import Ritmica.SchedulingFixtures
  alias Ritmica.{Catalog, Organizations}
  alias Ritmica.Catalog.Category

  test "public contacts belong to one location and can be cleared" do
    s = studio()
    other = add_branch(s)
    update = &Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, &1)
    assert {:ok, _} = update.(%{phone: "+79991234567", telegram_url: " https://t.me/one "})

    assert {:ok, %{telegram_url: "https://t.me/one", phone: "+79991234567"}} =
             Organizations.get_branch(s.owner.id, s.org.id, s.branch.id)

    assert {:ok, %{telegram_url: nil, phone: nil}} =
             Organizations.get_branch(s.owner.id, s.org.id, other.id)

    assert {:error, changes} =
             update.(%{
               instagram_url: "https://instagram.com.evil.test/x",
               telegram_url: "javascript:alert(1)",
               vk_url: "https://vk.com@evil.test/x",
               yandex_url: "https://yandex.ru/search/"
             })

    for field <- [:instagram_url, :telegram_url, :vk_url, :yandex_url],
        do: assert(changes.errors[field])

    assert {:ok, %{telegram_url: nil}} = update.(%{telegram_url: ""})
  end

  test "a legacy service form receives a field error for an incompatible category" do
    s = studio()

    {:ok, category} =
      Catalog.create_category(s.owner.id, s.org.id, %{name: "Group", format: "group"})

    attrs = %{name: "Lesson", category_id: category.id, duration_minutes: 30}
    assert {:error, changeset} = Catalog.create_service(s.owner.id, s.org.id, attrs)
    assert {"must match the category format", _} = changeset.errors[:service_type]

    assert {:ok, _} =
             Catalog.create_service(
               s.owner.id,
               s.org.id,
               Map.merge(attrs, %{service_type: "group", capacity: 2})
             )
  end

  test "a branch orders local and network categories independently, including future categories" do
    s = studio()
    org = s.org.id
    actor = s.owner.id
    branch = s.branch.id
    {:ok, other} = Organizations.create_branch(actor, org, %{name: "Second", time_zone: "UTC"})

    {:ok, local} =
      Catalog.save_branch_item(actor, org, branch, Category, nil, %{name: "Local"}, :new)

    {:ok, shared} = Catalog.create_category(actor, org, %{name: "Shared"})
    first = s.service.category_id
    assert {:ok, _} = Catalog.move_branch_category(actor, org, branch, shared.id, first)
    assert {:ok, _} = Catalog.move_branch_category(actor, org, branch, local.id, first)
    {:ok, added} = Catalog.create_category(actor, org, %{name: "Added later"})
    assert {:ok, cats} = Catalog.branch_categories(actor, org, branch)
    assert Enum.map(cats, & &1.id) == [shared.id, local.id, first, added.id]
    assert {:ok, cats} = Catalog.branch_categories(actor, org, other.id)
    assert Enum.map(cats, & &1.id) == [first, shared.id, added.id]

    assert {:error, :not_found} =
             Catalog.move_branch_category(actor, org, other.id, local.id, first)

    assert {:error, :not_found} =
             Catalog.set_branch_visibility(actor, org, branch, :category, local.id, false)
  end

  test "public catalog follows each branch's category order" do
    s = studio()
    org = s.org.id
    actor = s.owner.id
    public!(s)
    trainer = performer(s)
    {:ok, other} = Organizations.create_branch(actor, org, %{name: "Second", time_zone: "UTC"})
    offer(s, trainer, other)
    {:ok, next} = Catalog.create_category(actor, org, %{name: "Recovery"})

    {:ok, service} =
      Catalog.create_service(actor, org, %{
        name: "Massage",
        duration_minutes: 30,
        category_id: next.id
      })

    offer(%{s | service: service}, trainer, s.branch)
    offer(%{s | service: service}, trainer, other)

    assert {:ok, _} =
             Catalog.move_branch_category(actor, org, s.branch.id, next.id, s.service.category_id)

    assert {:ok, %{offerings: offers}} = Catalog.public_catalog(s.org.slug)

    assert Enum.map(offers, &{&1.branch.id, &1.category.id}) ==
             [
               {s.branch.id, next.id},
               {s.branch.id, s.service.category_id},
               {other.id, s.service.category_id},
               {other.id, next.id}
             ]
  end

  test "network offering online visibility and currency are set centrally" do
    alias Ritmica.Catalog.{Offering, ServiceStaff}
    s = studio()
    org = s.org.id
    actor = s.owner.id
    trainer = performer(s)
    offer = Repo.get_by!(Offering, service_id: s.service.id)

    row = %{
      "performer_id" => trainer.id,
      "branch_id" => s.branch.id,
      "price_minor" => 1000,
      "currency" => "EUR",
      "public" => "false",
      "revision" => Repo.revision(offer)
    }

    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [])
    assert {:error, :block_disabled} = ServiceStaff.save(actor, org, nil, s.service, [row])
    public!(s)

    assert {:error, :not_found} =
             Catalog.save_branch_offering(
               actor,
               org,
               s.branch.id,
               trainer.id,
               s.service.id,
               %{price_minor: 2},
               :any,
               false
             )

    assert {:ok, _} = ServiceStaff.save(actor, org, nil, s.service, [row])
    offer = Repo.reload!(offer)
    assert %{currency: "EUR", public: false} = offer

    duration =
      row
      |> Map.drop(["currency", "public"])
      |> Map.merge(%{"duration_minutes" => 35, "revision" => Repo.revision(offer)})

    assert {:ok, _} = ServiceStaff.save(actor, org, nil, s.service, [duration])
    assert %{currency: "EUR", public: false, duration_minutes: 35} = Repo.reload!(offer)
  end

  test "service and category visibility independently filter offers in their own branch" do
    s = studio()
    org = s.org.id
    actor = s.owner.id
    branch = s.branch.id
    public!(s)
    trainer = performer(s)
    {:ok, other} = Organizations.create_branch(actor, org, %{name: "Second", time_zone: "UTC"})
    offer(s, trainer, other)

    catalog = fn ->
      {:ok, %{offerings: offers}} = Ritmica.Publication.PublicCache.catalog(org, s.org.slug)
      Enum.map(offers, & &1.branch.id)
    end

    assert catalog.() == [branch, other.id]

    assert {:ok, _} =
             Catalog.set_branch_visibility(
               actor,
               org,
               branch,
               :category,
               s.service.category_id,
               false
             )

    assert {:ok, []} = Catalog.branch_categories(actor, org, branch)

    assert {:ok, [%{branch_visible: false}]} =
             Catalog.branch_categories(actor, org, branch, include_hidden: true)

    assert {:ok, [%{branch_visible: true}]} =
             Catalog.branch_service_definitions(actor, org, branch)

    assert {:ok, []} = Catalog.list_offerings(actor, org, branch)
    assert catalog.() == [other.id]

    assert {:ok, _} =
             Catalog.set_branch_visibility(actor, org, branch, :service, s.service.id, false)

    assert {:ok, _} =
             Catalog.set_branch_visibility(
               actor,
               org,
               branch,
               :category,
               s.service.category_id,
               true
             )

    assert {:ok, [%{branch_visible: false}]} =
             Catalog.branch_service_definitions(actor, org, branch)

    assert catalog.() == [other.id]

    assert {:ok, _} =
             Catalog.set_branch_visibility(actor, org, branch, :service, s.service.id, true)

    assert catalog.() == [branch, other.id]
  end
end
