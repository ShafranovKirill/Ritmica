defmodule Ritmica.SharedCatalogTest do
  use Ritmica.DataCase, async: false
  import Ritmica.TestFixtures
  alias Ritmica.{Catalog, Repo}
  alias Ritmica.Catalog.{Category, Service}

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "branch service and shared service return from the assigned person with the original search" do
    s = provisioned_business("catalog-trail")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    conn = staff_conn(s.owner, "catalog-trail@example.test")
    {:ok, p} = Catalog.create_performer(actor, org, %{name: "Trainer"})
    {:ok, _} = Catalog.assign_performer(actor, org, branch, p.id)

    for shared <- [false, true] do
      attrs = %{
        name: "Class #{shared}",
        duration_minutes: 45,
        price_min_minor: 5000,
        shared: shared
      }

      {:ok, item} = Catalog.save_branch_item(actor, org, branch, Service, nil, attrs, :new)

      {:ok, item} =
        Catalog.save_branch_item(
          actor,
          org,
          branch,
          Service,
          item.id,
          %{attrs | name: "Lesson #{shared}"},
          Repo.revision(item)
        )

      {:ok, _} =
        Catalog.save_branch_offering(
          actor,
          org,
          branch,
          p.id,
          item.id,
          if(shared,
            do: %{public: false, service_revision: Repo.revision(item)},
            else: %{price_minor: 5000, public: false}
          ),
          :new,
          false
        )

      url =
        RitmicaWeb.StudioNavigation.path(org, :services, branch, %{
          "q" => "Lesson",
          "service_info" => item.id
        })

      {:ok, card, _} = live(conn, url)
      assert has_element?(card, "#service-info h2", item.name)

      {:error, {:live_redirect, %{to: profile}}} =
        render_click(element(card, "#service-info a", "Trainer"))

      {:ok, person, _} = live(conn, profile)
      render_click(element(person, ".staff-profile-tabs a", "Услуги"))
      assert has_element?(person, ".admin-page-heading a[href='#{url}']")
      {:ok, card, _} = live(conn, url)

      assert has_element?(
               card,
               "#service-info [data-group-close][href='#{RitmicaWeb.StudioNavigation.path(org, :services, branch, %{"q" => "Lesson"})}']"
             )
    end
  end

  test "shared category requires review, preserves legacy route and limits branch staff" do
    s = provisioned_business("scope-editor")
    other = add_branch(s)
    org = s.org.id
    a = s.branch.id
    conn = staff_conn(s.owner, "scope-editor@example.test")

    {:ok, c} =
      Catalog.save_branch_item(s.owner.id, org, a, Category, nil, %{name: "Stretch"}, :new)

    path = RitmicaWeb.StudioNavigation.path(org, "categories", a)
    {:ok, view, _} = live(conn, path)
    view |> element("#edit-category-#{c.id}") |> render_click()
    form_id = "#editor-category-#{c.id}"
    view |> form(form_id, %{shared: true}) |> render_submit()
    assert has_element?(view, form_id <> " [role=status]", "Других локаций сейчас — 1")
    view |> form(form_id) |> render_submit()
    assert has_element?(view, "#category-#{c.id} .work-badge", "Общая")

    assert {:error, {:live_redirect, %{to: ^path}}} =
             live(conn, RitmicaWeb.NetworkWorkspace.path(org, "services/categories", a))

    admin = account("Local")
    grant(s.owner, s.org, admin, :admin, [other])

    assert {:ok, :admin} =
             Ritmica.Identity.update_role(
               s.operator.id,
               org,
               :admin,
               %{"catalog" => true, "edit_branch" => true},
               :any
             )

    assert {:ok, [category]} =
             Catalog.branch_categories(admin.id, org, other.id, include_hidden: true)

    assert {:error, :forbidden} =
             Catalog.save_branch_item(
               admin.id,
               org,
               other.id,
               Category,
               c.id,
               %{name: "Changed"},
               Repo.revision(category)
             )

    assert {:ok, _} =
             Catalog.set_branch_visibility(admin.id, org, other.id, :category, c.id, false)

    assert {:ok, []} = Catalog.branch_categories(admin.id, org, other.id)
    assert {:ok, [%{name: "Stretch"}]} = Catalog.branch_categories(s.owner.id, org, a)
  end

  test "a local editor assigns a performer without changing the shared definition" do
    s = provisioned_business("shared-staff")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    {:ok, p} = Catalog.create_performer(actor, org, %{name: "Trainer"})
    {:ok, _} = Catalog.assign_performer(actor, org, branch, p.id)

    {:ok, service} =
      Catalog.save_branch_item(
        actor,
        org,
        branch,
        Service,
        nil,
        %{name: "Lesson", duration_minutes: 45, price_min_minor: 5000, shared: true},
        :new
      )

    admin = account("Local")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    {:ok, :admin} =
      Ritmica.Identity.update_role(
        s.operator.id,
        org,
        :admin,
        %{"edit_branch" => true, "catalog" => true},
        :any
      )

    conn = staff_conn(admin, "local-assign@example.test")

    {:ok, view, _} =
      live(
        conn,
        RitmicaWeb.StudioNavigation.path(org, "services", branch, %{"service" => service.id})
      )

    refute has_element?(view, "#service-edit-dialog")
    refute has_element?(view, "#edit-service-#{service.id}")
    form_id = "#shared-staff-#{service.id}"
    assert has_element?(view, form_id)
    refute has_element?(view, form_id <> " [name=price]")
    view |> form(form_id) |> render_submit()

    assert {:ok, [%{price_minor: 5000, currency: "RUB"}]} =
             Catalog.list_offerings(actor, org, branch)

    view |> element("#visibility-service-#{service.id}") |> render_click()
    assert has_element?(view, "#detail-service-#{service.id}", "Отключено здесь")
    assert {:ok, []} = Catalog.list_offerings(actor, org, branch)
  end

  defp transition(s, item, shared) do
    save = fn attrs ->
      Catalog.save_branch_item(
        s.owner.id,
        s.org.id,
        s.branch.id,
        item.__struct__,
        item.id,
        attrs,
        Repo.revision(item)
      )
    end

    assert {:error, {:scope_review, review}} = save.(%{shared: shared})
    assert review.count > 0
    assert {:ok, updated} = save.(%{shared: shared, confirmation: review.token})
    updated
  end

  test "scope, terms, inherited branches and independent visibility" do
    s = provisioned_business("scope-catalog")
    a = s.branch.id
    b = add_branch(s).id
    org = s.org.id
    actor = s.owner.id

    assert {:ok, c} =
             Catalog.save_branch_item(actor, org, a, Category, nil, %{name: "Class"}, :new)

    assert {:ok, item} =
             Catalog.save_branch_item(
               actor,
               org,
               a,
               Service,
               nil,
               %{name: "Lesson", duration_minutes: 45, price_min_minor: 6000, category_id: c.id},
               :new
             )

    assert {:error, :local_category} =
             Catalog.save_branch_item(
               actor,
               org,
               a,
               Service,
               item.id,
               %{shared: true},
               Repo.revision(item)
             )

    c = transition(s, c, true)
    shared = transition(s, item, true)

    assert {:error, :dependent_services} =
             Catalog.save_branch_item(
               actor,
               org,
               a,
               Category,
               c.id,
               %{shared: false},
               Repo.revision(c)
             )

    assert {:ok, _} = Catalog.set_branch_visibility(actor, org, b, :service, item.id, false)
    assert {:ok, _} = Catalog.set_branch_visibility(actor, org, b, :category, c.id, false)
    assert {:ok, _} = Catalog.set_branch_visibility(actor, org, b, :category, c.id, true)

    assert {:ok, updated} =
             Catalog.save_branch_item(
               actor,
               org,
               a,
               Service,
               item.id,
               %{price_min_minor: 9000},
               Repo.revision(shared)
             )

    assert {:error, :stale_editor} =
             Catalog.save_branch_item(
               actor,
               org,
               a,
               Service,
               item.id,
               %{price_min_minor: 500},
               Repo.revision(shared)
             )

    assert {:ok, [%{branch_visible: false, price_min_minor: 9000}]} =
             Catalog.branch_service_definitions(actor, org, b)

    assert {:ok, _} = Catalog.set_branch_visibility(actor, org, b, :service, item.id, true)

    assert {:ok, [%{branch_visible: true, price_min_minor: 9000}]} =
             Catalog.branch_service_definitions(actor, org, b)

    # Space validation runs after inheritance in the same transaction.
    count = fn ->
      Ritmica.OrganizationStorage.run(org, fn ->
        {:ok, Repo.aggregate("service_branches", :count)}
      end)
    end

    assert {:ok, before_count} = count.()

    assert {:error, {:space, 0, _}} =
             Ritmica.Organizations.create_branch(actor, org, %{
               name: "Invalid",
               time_zone: "Europe/Moscow",
               spaces: [%{name: "Invalid room", mode: "shared"}]
             })

    assert {:ok, ^before_count} = count.()
    assert {:ok, [_, _]} = Ritmica.Organizations.list_branches(actor, org)
    third = add_branch(s, "Third").id
    assert {:ok, [%{unified: true}]} = Catalog.branch_service_definitions(actor, org, third)
    assert {:ok, []} = Catalog.list_offerings(actor, org, third)
    assert {:ok, p} = Catalog.create_performer(actor, org, %{name: "Staff"})
    assert {:ok, _} = Catalog.assign_performer(actor, org, a, p.id)

    assert {:error, :shared_terms} =
             Catalog.put_offering(actor, org, a, p.id, item.id, %{price_minor: 1})

    assert {:ok, _} = Catalog.put_offering(actor, org, a, p.id, item.id, %{price_minor: 9000})

    assert {:ok, updated} =
             Catalog.save_branch_item(
               actor,
               org,
               a,
               Service,
               item.id,
               %{price_min_minor: 10000},
               Repo.revision(updated)
             )

    assert {:ok, [%{price_minor: 10000}]} = Catalog.list_offerings(actor, org, a)
    assert {:ok, [offer]} = Catalog.list_offerings(actor, org, a)

    for attrs <- [%{currency: "EUR"}, %{price_minor: 20}, %{duration_minutes: 10}] do
      assert {:error, :shared_terms} =
               Catalog.save_branch_offering(
                 actor,
                 org,
                 a,
                 p.id,
                 item.id,
                 attrs,
                 Repo.revision(offer),
                 false
               )
    end

    assert {:ok, _} = Catalog.set_branch_visibility(actor, org, a, :category, c.id, false)
    assert {:ok, []} = Catalog.list_offerings(actor, org, a)
    assert {:ok, _} = Catalog.set_branch_visibility(actor, org, a, :category, c.id, true)
    assert {:ok, [^offer]} = Catalog.list_offerings(actor, org, a)
    assert transition(s, updated, false).owner_branch_id == a
    assert {:ok, []} = Catalog.branch_service_definitions(actor, org, b)
    assert transition(s, c, false).owner_branch_id == a
  end

  test "journal uses common price and duration only for new bookings" do
    import Ritmica.SchedulingFixtures
    alias Ritmica.Scheduling.Booking
    s = studio("shared-booking")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id

    {:ok, service} =
      Catalog.save_branch_item(
        actor,
        org,
        branch,
        Service,
        nil,
        %{name: "Shared lesson", duration_minutes: 30, price_min_minor: 150_000, shared: true},
        :new
      )

    s = %{s | service: service}
    trainer = performer(s)
    shift(s, trainer)
    book = fn key, request -> Ritmica.Bookings.book(actor, org, key, s.customer.id, [request]) end
    assert {:ok, [old]} = book.("shared-old", selection(s, moment(s, ~T[09:00:00]), trainer))

    assert {:ok, _} =
             Catalog.save_branch_item(
               actor,
               org,
               branch,
               Service,
               service.id,
               %{price_min_minor: 180_000, duration_minutes: 45},
               Repo.revision(service)
             )

    req = selection(s, moment(s, ~T[11:00:00]), trainer)
    assert {:error, _} = book.("shared-override", Map.put(req, :duration_minutes, 15))

    assert {:ok, _} =
             Catalog.set_branch_visibility(actor, org, branch, :service, service.id, false)

    assert {:error, _} = book.("shared-hidden", req)

    assert {:ok, _} =
             Catalog.set_branch_visibility(actor, org, branch, :service, service.id, true)

    assert {:ok, [new]} = book.("shared-new", req)
    assert %{price_minor: 150_000, terms: %{"duration_minutes" => 30}} = Repo.get!(Booking, old)
    assert %{price_minor: 180_000, terms: %{"duration_minutes" => 45}} = Repo.get!(Booking, new)
  end
end
