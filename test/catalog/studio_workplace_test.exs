defmodule Ritmica.StudioWorkplaceTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures

  import Ritmica.WorkplaceFixtures,
    only: [capture_workplace_mail: 0, staff_conn: 2, age_workplace_challenges: 1, shift_code: 1]

  alias Ritmica.{Identity, Mail, Workplace}

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "an old undo does not overwrite a category saved by another owner" do
    s = provisioned_studio("category-undo-conflict")
    second_owner = account("Second owner")
    grant(s.owner, s.org, second_owner, :owner)
    category_id = s.service.category_id
    path = "/panel/companies/#{s.org.id}/network/services/categories"
    first_conn = staff_conn(s.owner, "category-first@example.test")
    second_conn = staff_conn(second_owner, "category-second@example.test")
    {:ok, first, _} = live(first_conn, path)
    first |> element("#edit-category-#{category_id}") |> render_click()
    first |> form("#editor-category-#{category_id}", name: "Первая правка") |> render_submit()
    assert has_element?(first, "#category-order strong", "Первая правка")
    assert has_element?(first, "ritmica-toast button[phx-click=undo-studio]", "Отменить")

    {:ok, second, _} = live(second_conn, path)
    second |> element("#edit-category-#{category_id}") |> render_click()
    second |> form("#editor-category-#{category_id}", name: "Свежая правка") |> render_submit()
    assert has_element?(second, "#category-order strong", "Свежая правка")

    first |> element("ritmica-toast button[phx-click=undo-studio]", "Отменить") |> render_click()
    assert has_element?(first, "ritmica-toast", "Данные изменились. Отмена действия недоступна.")
    {:ok, reopened, _} = live(first_conn, path)
    assert has_element?(reopened, "#category-order strong", "Свежая правка")

    prefix = Ritmica.OrganizationStorage.studio_prefix(s.org.id)

    assert Repo.get!(Ritmica.Catalog.Category, category_id, prefix: prefix).name ==
             "Свежая правка"

    refute Repo.get_by(Ritmica.Audit, [action: "category.undo", subject_id: category_id],
             prefix: prefix
           )
  end

  test "deleting an empty category requires confirmation and leaves an audit event" do
    s = studio("category-delete")
    {:ok, category} = Ritmica.Catalog.create_category(s.owner.id, s.org.id, %{name: "Временная"})
    conn = staff_conn(s.owner, "category-delete@example.test")
    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/services/categories")

    render_click(element(view, "#delete-category-#{category.id}"))
    assert has_element?(view, "#category-delete-dialog", "Временная")
    render_click(element(view, "#category-delete-dialog [phx-click=delete-category]"))
    refute has_element?(view, "#category-#{category.id}")
    assert has_element?(view, "[role=status]", "Категория удалена.")

    assert Ritmica.Repo.get_by(Ritmica.Audit,
             organization_id: s.org.id,
             subject_id: category.id,
             action: "category.deleted"
           )
  end

  test "deletion respects category ownership, revision and services" do
    s = studio("category-delete-guards")
    actor = s.owner.id
    org = s.org.id
    {:ok, category} = Ritmica.Catalog.create_category(actor, org, %{name: "Yoga"})
    revision = Ritmica.Repo.revision(category)

    assert {:error, :not_found} =
             Ritmica.Catalog.delete_category(actor, org, s.branch.id, category.id, revision)

    {:ok, edited} = Ritmica.Catalog.update_category(actor, org, category.id, %{name: "Dance"})

    assert {:error, :stale_editor} =
             Ritmica.Catalog.delete_category(actor, org, nil, category.id, revision)

    {:ok, _} =
      Ritmica.Catalog.create_service(actor, org, %{
        name: "Class",
        category_id: category.id,
        duration_minutes: 60
      })

    assert {:error, :category_in_use} =
             Ritmica.Catalog.delete_category(
               actor,
               org,
               nil,
               category.id,
               Ritmica.Repo.revision(edited)
             )

    assert Ritmica.Repo.get!(Ritmica.Catalog.Category, category.id).name == "Dance"
  end

  test "network category can be undone from the success toast" do
    s = studio("category-undo-toast")
    conn = staff_conn(s.owner, "category-undo-toast@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/services/categories")

    render_click(element(view, "#add_category-trigger"))
    render_submit(form(view, "#editor-category-new", %{name: "Временная категория"}))

    assert has_element?(view, "#category-order strong", "Временная категория")
    assert has_element?(view, "[phx-click=undo-studio]", "Отменить")

    render_click(element(view, "[phx-click=undo-studio]"))

    refute has_element?(view, "#category-order strong", "Временная категория")
    assert has_element?(view, "[role=status]", "Действие отменено.")
    refute has_element?(view, "[phx-click=undo-studio]")
  end

  test "category edit can be restored from the success toast" do
    s = studio("category-edit-undo-toast")

    {:ok, category} =
      Ritmica.Catalog.create_category(s.owner.id, s.org.id, %{name: "Первое название"})

    conn = staff_conn(s.owner, "category-edit-undo-toast@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/services/categories")

    render_click(element(view, "#edit-category-#{category.id}"))
    render_submit(form(view, "#editor-category-#{category.id}", %{name: "Второе название"}))

    assert has_element?(view, "#category-order strong", "Второе название")
    render_click(element(view, "[phx-click=undo-studio]"))

    assert has_element?(view, "#category-order strong", "Первое название")
    refute has_element?(view, "#category-order strong", "Второе название")
  end

  test "a master edits public contacts from settings and can undo them" do
    s = studio("master-contacts", :master)
    owner = staff_conn(s.owner, "master-contacts@example.test")
    base = "/panel/companies/#{s.org.id}/settings"
    {:ok, view, _} = live(owner, base <> "?branch=#{s.branch.id}")
    path = base <> "/locations?branch=#{s.branch.id}&via=settings"
    assert has_element?(view, "a[href='#{path}']", "Настройки мастера")
    {:ok, editor, _} = live(owner, path)
    form_id = "#editor-branch-#{s.branch.id}"

    for field <- ~w(instagram_url vk_url telegram_url yandex_url) do
      assert has_element?(editor, "#{form_id} input[name=#{field}]")
    end

    editor |> form(form_id, %{telegram_url: "https://t.me/master"}) |> render_submit()
    read = fn -> Ritmica.Organizations.get_branch(s.owner.id, s.org.id, s.branch.id) end
    assert {:ok, %{telegram_url: "https://t.me/master"}} = read.()
    editor |> element("[phx-click=undo-studio]") |> render_click()
    assert {:ok, %{telegram_url: nil}} = read.()
  end

  test "branch profile and slug save and undo together" do
    s = studio("branch-profile-slug")
    conn = staff_conn(s.owner, "slug-profile@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/settings/locations?branch=#{s.branch.id}")

    form_id = "#editor-branch-#{s.branch.id}"
    slug = fn -> Ritmica.SiteAddresses.branch_path(s.org.id, s.branch.id) end

    name = fn ->
      elem(Ritmica.Organizations.get_branch(s.owner.id, s.org.id, s.branch.id), 1).name
    end

    original = slug.()
    assert has_element?(view, "#branch-main-#{s.branch.id} input[name=path][value='#{original}']")
    refute has_element?(view, "#{form_id} details input[name=path]")

    view |> form(form_id, %{name: "Renamed", path: "invalid slug!"}) |> render_submit()
    assert has_element?(view, "#{form_id} [name=path][aria-invalid=true]")
    assert name.() == s.branch.name
    assert slug.() == original

    view |> form(form_id, %{name: "Renamed", path: "weekday-studio"}) |> render_submit()
    assert name.() == "Renamed"
    assert slug.() == "weekday-studio"
    view |> element("[phx-click=undo-studio]") |> render_click()
    assert name.() == s.branch.name
    assert slug.() == original
  end

  test "published slug stays visible in the main panel and is excluded from edits" do
    s = studio("fixed-branch-slug")
    public!(s)
    performer(s)
    {:ok, _} = Ritmica.Publication.save_draft(s.owner.id, s.org.id, %{})
    {:ok, _} = publish_site(s.operator, s.owner, s.org)
    conn = staff_conn(s.owner, "fixed-slug@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/settings/locations?branch=#{s.branch.id}")

    slug = Ritmica.SiteAddresses.branch_path(s.org.id, s.branch.id)
    field = "#branch-main-#{s.branch.id} #branch-slug-#{s.branch.id}"
    assert has_element?(view, "#{field} input[readonly][value='#{slug}']:not([name])")
    assert is_nil(Ritmica.SiteAddresses.branch_url(s.org.id, s.branch.id))
    refute has_element?(view, "#{field} a")
    refute has_element?(view, "#editor-branch-#{s.branch.id} input[name=path]")
  end

  test "new branch can be undone from the success toast" do
    s = studio("branch-undo-toast")
    conn = staff_conn(s.owner, "branch-undo-toast@example.test")

    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/locations")
    render_click(element(view, "#add_branch-trigger"))

    render_submit(
      form(view, "#editor-branch-new", %{
        name: "Временная локация",
        address: "Невский, 5",
        time_zone: "Europe/Moscow"
      })
    )

    assert has_element?(view, ".studio-branch-list strong", "Временная локация")
    render_click(element(view, "[phx-click=undo-studio]"))

    refute has_element?(view, ".studio-branch-list strong", "Временная локация")
    assert has_element?(view, "[role=status]", "Действие отменено.")
  end

  test "organization rename can be restored from the success toast" do
    s = studio("organization-name-undo-toast")
    original_name = s.org.name
    conn = staff_conn(s.owner, "organization-name-undo-toast@example.test")

    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/settings/profile")

    render_submit(form(view, "#editor-organization-new", %{name: "Временное название"}))
    assert has_element?(view, "input[name=name][value='Временное название']")

    render_click(element(view, "[phx-click=undo-studio]"))

    assert has_element?(view, "input[name=name][value='#{original_name}']")
    assert has_element?(view, "[role=status]", "Действие отменено.")
  end

  test "booking rules can be restored from the success toast" do
    s = studio("booking-rules-undo-toast")
    original_step = Ritmica.Repo.reload!(s.branch).booking_step_minutes
    changed_step = if original_step == 15, do: 20, else: 15
    conn = staff_conn(s.owner, "booking-rules-undo-toast@example.test")

    {:ok, view, _} =
      live(
        conn,
        "/panel/companies/#{s.org.id}/online-booking/availability?branch=#{s.branch.id}"
      )

    render_submit(
      form(view, "#editor-availability-#{s.branch.id}", %{booking_step_minutes: changed_step})
    )

    assert Ritmica.Repo.reload!(s.branch).booking_step_minutes == changed_step
    render_click(element(view, "[phx-click=undo-studio]"))

    assert Ritmica.Repo.reload!(s.branch).booking_step_minutes == original_step
    assert has_element?(view, "[role=status]", "Действие отменено.")
  end

  test "category undo action clears when navigating to another editor" do
    s = studio("category-undo-navigation")
    conn = staff_conn(s.owner, "category-undo-navigation@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/services/categories")

    render_click(element(view, "#add_category-trigger"))
    render_submit(form(view, "#editor-category-new", %{name: "Временная категория"}))
    assert has_element?(view, "[phx-click=undo-studio]")

    category =
      Ritmica.Repo.get_by!(Ritmica.Catalog.Category,
        organization_id: s.org.id,
        name: "Временная категория"
      )

    render_click(element(view, "#edit-category-#{category.id}"))

    refute has_element?(view, "[phx-click=undo-studio]")
  end

  test "service and checkout link to prepayment settings which validate online payment" do
    s = studio("prepayment-editors")

    {:ok, _} =
      Ritmica.Organizations.set_blocks(s.operator.id, s.org.id, [:online_booking, :payments])

    {:ok, _} =
      Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
        payment_modes: ["onsite"]
      })

    conn = staff_conn(s.owner, "prepayment-editor@example.test")
    root = "/panel/companies/#{s.org.id}"
    path = "#{root}/network/services?service=#{s.service.id}"
    {:ok, view, _} = live(conn, path)
    editor = "#editor-service-#{s.service.id}"

    refute has_element?(view, "#{editor} [name=prepayment_required]")

    {:ok, finance, _} =
      view
      |> element(
        "#{editor} a[href*='/settings/prepayment'][href*='detail=#{s.service.id}']",
        "Настройки"
      )
      |> render_click()
      |> follow_redirect(conn)

    {:ok, checkout, _} = live(conn, "#{root}/finance/checkout")
    refute has_element?(checkout, "#finance-policy, [id^=finance-row-]")

    {:ok, settings, _} =
      checkout |> element("header a", "Настройки") |> render_click() |> follow_redirect(conn)

    assert has_element?(
             settings,
             "#branch-settings-tabs a[aria-current=page]",
             "Предоплата услуг"
           )

    assert has_element?(finance, "#finance-policy [role=alert] a[href='#{path}']")

    render_submit(element(finance, "#finance-policy"), %{
      "values" => %{"enabled" => "on", "late" => "0", "no_show" => "0"}
    })

    assert render(finance) =~ "Для предоплаты разрешите оплату онлайн"
    refute Repo.exists?(Ritmica.Payments.Policy)
  end

  test "one service form saves online settings, group capacity and inherited staff terms" do
    s = studio("service-tabs")
    {:ok, _} = Ritmica.Organizations.set_booking_english(s.owner.id, s.org.id, true)
    public!(s)
    person = performer(s)
    key = "#{s.branch.id}-#{person.id}"
    conn = staff_conn(s.owner, "service-tabs@example.test")
    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/services?add_service=1")
    form_id = "#editor-service-new"
    assert has_element?(view, "input[name='translations[en][public_name]']")
    assert has_element?(view, "dialog [role=tab]", "Расширенные настройки")

    options = %{
      "range_enabled" => "true",
      "service_type" => "group",
      "trial_enabled" => "true",
      "staff" => %{key => %{"selected" => "true"}}
    }

    render_change(element(view, form_id), options)
    assert has_element?(view, "input[name=capacity]")
    assert has_element?(view, "input[name=trial_price]")
    assert has_element?(view, "dialog .service-staff-row", person.name)

    description =
      ~s(tiptap:{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"Описание"}]}]})

    params =
      Map.merge(options, %{
        "name" => "Групповая растяжка",
        "category_id" => "",
        "price_min" => "800",
        "price_max" => "1200",
        "duration_hours" => "1",
        "duration_part" => "15",
        "trial_price" => "0",
        "capacity" => "8",
        "booking_visible" => "false",
        "public_name" => "Растяжка",
        "translations" => %{"en" => %{"public_name" => "Stretching"}},
        "receipt_name" => "Занятие",
        "public_description_html" => description,
        "reminder_interval" => "2m",
        "auto_redeem" => "true",
        "staff" => %{
          key => %{
            "selected" => "true",
            "branch_id" => to_string(s.branch.id),
            "performer_id" => to_string(person.id),
            "price" => "",
            "duration_minutes" => "90"
          }
        }
      })

    render_submit(element(view, form_id), Map.put(params, "price_max", "700"))
    assert has_element?(view, "input[name=price_max][aria-invalid=true]")
    refute Ritmica.Repo.get_by(Ritmica.Catalog.Service, name: params["name"])
    render_submit(element(view, form_id), params)
    refute has_element?(view, "dialog")
    service = Ritmica.Repo.get_by!(Ritmica.Catalog.Service, name: params["name"])
    assert service.translations["en"]["public_name"] == "Stretching"

    assert %{
             price_min_minor: 80000,
             price_max_minor: 120_000,
             category_id: nil,
             capacity: 8,
             duration_minutes: 75,
             trial_price_minor: 0,
             booking_visible: false,
             public_name: "Растяжка",
             public_description: "Описание",
             receipt_name: "Занятие",
             reminder_interval: "2m",
             auto_redeem: true
           } = service

    assert %{price_minor: 80000, inherits_price: true, duration_minutes: 90} =
             Ritmica.Repo.get_by!(Ritmica.Catalog.Offering,
               service_id: service.id,
               performer_id: person.id
             )

    {:ok, edit, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/services?service=#{service.id}")

    editor = "#editor-service-#{service.id}"
    assert has_element?(edit, ".service-team-action [data-remove-service-staff='#{key}']")

    offering =
      Ritmica.Repo.get_by!(Ritmica.Catalog.Offering,
        service_id: service.id,
        performer_id: person.id
      )

    removed = %{
      "staff" => %{
        key => %{
          "selected" => "removed",
          "performer_id" => to_string(person.id),
          "branch_id" => to_string(s.branch.id),
          "revision" => Ritmica.Repo.revision(offering)
        }
      }
    }

    render_change(element(edit, editor), removed)
    refute has_element?(edit, ".service-staff-row", person.name)
    assert Ritmica.Repo.get(Ritmica.Catalog.Offering, offering.id)
    render_submit(form(edit, editor))
    refute has_element?(edit, "dialog")
    refute Ritmica.Repo.get(Ritmica.Catalog.Offering, offering.id)

    assert Ritmica.Repo.get_by!(Ritmica.Catalog.Offering,
             service_id: s.service.id,
             performer_id: person.id
           )
  end

  test "editing a service preserves an existing duration outside the five-minute interval" do
    s = studio("legacy-service-duration")

    {:ok, service} =
      Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{duration_minutes: 67})

    conn = staff_conn(s.owner, "legacy-service-duration@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/services?service=#{service.id}")

    assert has_element?(view, "input[name=duration_part][value='7'][checked]")
    refute has_element?(view, "input[name=duration_part][value='8']")
    render_submit(form(view, "#editor-service-#{service.id}", %{name: "Другое название"}))
    assert %{name: "Другое название", duration_minutes: 67} = Ritmica.Repo.reload!(service)
  end

  test "the role dialog changes an existing administrator's permissions" do
    s = studio("role-editor")
    admin = account("Administrator")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    conn = Ritmica.WorkplaceFixtures.operator_visit_conn(s, "role-editor@example.test")

    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/team/roles")
    view |> element("#edit_role-admin") |> render_click()
    assert has_element?(view, "#role-dialog")

    assert has_element?(
             view,
             "fieldset:has(input[name=refund_payments][type=checkbox]) legend",
             "Финансы"
           )

    assert has_element?(
             view,
             "fieldset:has(input[name=view_contacts][type=checkbox]) legend",
             "Клиенты и CRM"
           )

    assert has_element?(view, "#role-dialog [name=data_scope][value=branches]")
    assert has_element?(view, "#role-summary", "Контакты скрыты")
    assert has_element?(view, "#role-summary", "только записи")

    view
    |> form("#editor-role-admin", %{"view_contacts" => "true", "network_catalog" => true})
    |> render_submit()

    refute has_element?(view, "#role-dialog")

    assert {:ok, %{view_contacts: true}} =
             Ritmica.Access.authorize(admin.id, s.org.id, :customers)

    assert {:error, :forbidden} = Ritmica.Catalog.list_services(admin.id, s.org.id)
    view |> element("#edit_role-admin") |> render_click()
    assert has_element?(view, "#role-dialog input[name=network_catalog][checked]")
  end

  test "an operator limits a role to its linked employee and permission-only updates preserve the scope" do
    s = studio("role-data-scope")
    admin = account("Инструктор")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    own = performer(s, "Своя карточка")
    peer = performer(s, "Другой сотрудник")
    conn = Ritmica.WorkplaceFixtures.operator_visit_conn(s, "role-scope-owner@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/team/roles?edit_role=admin")

    render_change(element(view, "#editor-role-admin"), %{
      "policy_for" => "admin",
      "data_scope" => "own"
    })

    assert has_element?(view, "#role-summary", "Выгрузка XLSX недоступна")
    refute has_element?(view, "#editor-role-admin input[name=reports]")
    assert has_element?(view, "#editor-role-admin input[name=personal_stats]")
    view |> form("#editor-role-admin", %{"catalog" => true, "journal" => true}) |> render_submit()

    assert {:error, :staff_profile_required} =
             Ritmica.Access.authorize(admin.id, s.org.id, :journal)

    assert {:ok, _} =
             Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, own.id, admin.id)

    assert {:ok, [visible]} = Ritmica.Catalog.branch_performers(admin.id, s.org.id, s.branch.id)
    assert visible.id == own.id

    assert {:ok, _} =
             Identity.update_role(
               s.org.created_by_id,
               s.org.id,
               :admin,
               %{"finance" => true},
               :any
             )

    assert {:error, :forbidden} = Ritmica.Access.authorize(admin.id, s.org.id, :finance)
    assert {:ok, scope} = Ritmica.Access.authorize(admin.id, s.org.id, :journal)
    refute Ritmica.Scheduling.Scope.performer_allowed?(scope, peer.id)
    assert {:ok, [workspace]} = Ritmica.Organizations.list_for_account(admin.id)
    assert Ritmica.Permissions.own_only?(workspace)
    assert Ritmica.Permissions.profile(workspace) == :admin

    assert {:ok, _} =
             Identity.update_role(
               s.org.created_by_id,
               s.org.id,
               :admin,
               %{"data_scope" => "branches"},
               :any
             )

    assert {:ok, list} = Ritmica.Catalog.branch_performers(admin.id, s.org.id, s.branch.id)
    assert Enum.any?(list, &(&1.id == peer.id))
  end

  test "an own-scoped custom role requires a common branch between profile and membership" do
    s = studio("role-branch-intersection")
    second = add_branch(s)
    employee = account("Инструктор")
    performer = performer(s, "Своя карточка", second)
    policy = %{"data_scope" => "own", "journal" => true}

    {:ok, key} =
      Identity.create_role(s.org.created_by_id, s.org.id, "Инструктор", :admin, policy, :any)

    grant(s.owner, s.org, employee, key, [s.branch])

    {:ok, _} =
      Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, performer.id, employee.id)

    assert {:ok, []} = Ritmica.Organizations.list_branches(employee.id, s.org.id)
    assert [] == Ritmica.Organizations.workplace_branches(employee.id)

    assert {:error, :staff_profile_required} =
             Ritmica.Access.authorize(employee.id, s.org.id, :journal)

    {:ok, _} = Ritmica.Catalog.assign_performer(s.owner.id, s.org.id, s.branch.id, performer.id)

    {:ok, ^key} =
      Identity.update_custom_role(
        s.org.created_by_id,
        s.org.id,
        key,
        "Инструктор",
        %{"journal" => true},
        :any
      )

    assert {:ok, member} = Ritmica.Access.authorize(employee.id, s.org.id, :journal)
    assert Ritmica.Permissions.own_only?(member)
    assert Ritmica.Permissions.profile(member) == key
    assert {:error, :not_found} = Ritmica.Access.branch(member, second.id)
  end

  test "operators create a named role from a template and edit its permissions" do
    s = studio("role-templates")
    conn = Ritmica.WorkplaceFixtures.operator_visit_conn(s, "role-templates@example.test")
    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/team/roles")
    assert has_element?(view, "li", "Администратор (запись и клиенты)")
    view |> element("#add_role-trigger") |> render_click()
    editor = "#editor-role-new"
    assert has_element?(view, editor <> " input[name=journal][checked]")
    refute has_element?(view, editor <> " input[name=finance][checked]")

    view
    |> form(editor, %{"name" => "Старший администратор", "base" => "admin"})
    |> render_change()

    assert has_element?(view, editor <> " input[name=finance][checked]")
    view |> form(editor, %{"finance" => false}) |> render_submit()
    refute has_element?(view, "#role-dialog")

    assert {:ok, %{role_policies: policies}} =
             Identity.role_settings(s.org.created_by_id, s.org.id)

    [key] = Enum.filter(Map.keys(policies), &String.starts_with?(&1, "custom-"))
    refute Ritmica.Permissions.checked?(key, policies, :finance)
    view |> element("#edit_role-#{key}") |> render_click()

    view
    |> form("#editor-role-#{key}", %{"name" => "Менеджер студии", "reports" => false})
    |> render_submit()

    assert has_element?(view, "li", "Менеджер студии")
    refute has_element?(view, "li", "Старший администратор")
  end

  test "team directory filters and keeps dismissed employees in the archive" do
    s = studio("team-directory")
    second = add_branch(s)
    anna = performer(s, "Анна", second)
    zoe = performer(s, "Зоя", second)
    other = performer(s, "Борис")
    conn = staff_conn(s.owner, "directory-owner@example.test")
    path = "/panel/companies/#{s.org.id}/network/team?branch=#{s.branch.id}"
    {:ok, view, _} = live(conn, path)

    refute has_element?(view, "#team-sort")
    refute has_element?(view, "#team-table a", "→")

    render_change(element(view, "#team-filters"), %{
      "team_role" => "none",
      "team_branch" => to_string(second.id)
    })

    assert has_element?(view, "#team-table tbody tr:first-child", anna.name)
    assert has_element?(view, "#team-table tbody tr:last-child", zoe.name)
    refute has_element?(view, "#team-performer-#{other.id}")

    assert has_element?(
             view,
             "#team-performer-#{anna.id} a[href*='team/#{anna.id}?branch=#{s.branch.id}']"
           )

    row = "#team-performer-#{anna.id}"

    assert has_element?(
             view,
             row <>
               " a[href='/panel/companies/#{s.org.id}/settings/locations?branch=#{second.id}']",
             second.name
           )

    refute has_element?(view, row <> " a", "Без доступа")

    actions = "#team-actions-performer-#{anna.id}"
    assert has_element?(view, actions <> " a", "Открыть карточку")

    {:ok, card, _} =
      view |> element(actions <> " a", "Уволить") |> render_click() |> follow_redirect(conn)

    assert has_element?(card, "#dismiss-staff-dialog", anna.name)
    render_click(element(card, "#dismiss-staff-dialog button[phx-click=dismiss-staff]"))
    {:ok, view, _} = live(conn, path)
    refute has_element?(view, "#team-performer-#{anna.id}")
    render_change(element(view, "#team-filters"), %{"team_status" => "dismissed"})
    assert has_element?(view, "#team-performer-#{anna.id}", "Уволен")
    refute has_element?(view, "#edit_performer-#{anna.id}")
    refute has_element?(view, actions <> " a", "Уволить")
  end

  test "dismissal links to appointments that must be reassigned" do
    s = studio("team-dismissal-conflicts")
    person = performer(s)
    shift(s, person)

    {:ok, [booking]} =
      Ritmica.Bookings.book(s.owner.id, s.org.id, "dismiss-conflict", s.customer.id, [
        %{
          branch_id: s.branch.id,
          performer_id: person.id,
          service_id: s.service.id,
          starts_at: moment(s, ~T[10:00:00])
        }
      ])

    conn = staff_conn(s.owner, "dismiss-conflict@example.test")
    {:ok, view, _} = live(conn, "/panel/companies/#{s.org.id}/network/team")

    render_click(element(view, "#open-performer-#{person.id}"))
    assert has_element?(view, "#staff-info", person.name)

    {:ok, view, _} =
      view |> element("#staff-profile-link") |> render_click() |> follow_redirect(conn)

    render_click(element(view, "#staff-dismiss"))
    render_click(element(view, "#dismiss-staff-dialog button[phx-click=dismiss-staff]"))
    assert has_element?(view, "#dismiss-staff-dialog [role=alert]")

    assert has_element?(
             view,
             "#dismiss-staff-dialog a[href*='/visits/#{booking}?']",
             s.branch.name
           )

    assert is_nil(Repo.get!(Ritmica.Catalog.Performer, person.id).dismissed_at)
  end

  test "an employee can accept a branch role from their employee editor" do
    s = studio("profile-role")
    person = performer(s)
    conn = staff_conn(s.owner, "assigner@example.test")
    team_path = "/panel/companies/#{s.org.id}/network/team?branch=#{s.branch.id}"

    {:ok, team, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/team/#{person.id}?action=edit")

    team |> form("#editor-performer-#{person.id}", %{"role" => "admin"}) |> render_change()

    team
    |> form("#editor-performer-#{person.id}", %{
      "email" => "branch-role@example.test",
      "branch_ids" => [to_string(s.branch.id)]
    })
    |> render_submit()

    assert render(team) =~ "Ожидает принятия"
    {:ok, team, _} = live(conn, team_path)
    assert has_element?(team, "#team-performer-#{person.id}", "Администратор")
    refute has_element?(team, "a", "Назначить роль")

    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        Repo.get!(Mail.SystemDelivery, job.args["delivery_id"]).system_purpose ==
          "workplace_invite"
      end)

    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: body}}
    [_, token] = Regex.run(~r/\?token=([\w-]+)/, body)
    {:ok, actor} = Workplace.find_or_provision("branch-role@example.test", person.name)
    assert {:ok, %{role: :admin}} = Identity.accept_invitation(actor, token)
    assert {:ok, [%{account_id: ^actor}]} = Ritmica.Catalog.list_performers(s.owner.id, s.org.id)
    {:ok, team, _} = live(conn, team_path)
    assert has_element?(team, "#team-performer-#{person.id}", "Администратор")
  end

  test "staff work locations survive cancellation and are independent of login grants" do
    s = studio("staff-work-and-access")
    second = add_branch(s, "Парк")
    conn = staff_conn(s.owner, "work-access-owner@example.test")
    team = "/panel/companies/#{s.org.id}/network/team?branch=#{s.branch.id}"
    {:ok, view, _} = live(conn, team <> "&add_performer=1")
    create = "#editor-performer-new"

    assert has_element?(view, create, "без учётной записи")
    refute has_element?(view, create <> " input[name=email]")

    locations = Enum.map([s.branch.id, second.id], &to_string/1)
    render_submit(form(view, create, %{"name" => "Тренер Смирнова", "branch_ids" => locations}))

    assert {:ok, [%{account_id: nil} = person]} =
             Ritmica.Catalog.list_performers(s.owner.id, s.org.id)

    path =
      "/panel/companies/#{s.org.id}/network/team/#{person.id}?branch=#{s.branch.id}&action=edit"

    editor = "#editor-performer-#{person.id}"
    {:ok, view, _} = live(conn, path)

    render_change(form(view, editor, %{"branch_ids" => [to_string(second.id)]}))
    render_click(element(view, "#staff-edit-dialog [data-group-close]"))
    refute has_element?(view, editor)
    assert Ritmica.Catalog.Assignments.assigned?(s.org.id, :performer, person.id, s.branch.id)
    assert Ritmica.Catalog.Assignments.assigned?(s.org.id, :performer, person.id, second.id)

    {:ok, view, _} = live(conn, path)
    render_change(form(view, editor, %{"role" => "performer"}))
    render_change(form(view, editor, %{"scope" => "custom", "access_method" => "password"}))

    render_submit(
      form(view, editor, %{
        "branch_ids" => locations,
        "grant_ids" => [to_string(second.id)],
        "email" => "work-access-staff@example.test",
        "password" => "Strong-start-password!"
      })
    )

    refute has_element?(view, editor)
    assert {:ok, [%{account_id: account}]} = Ritmica.Catalog.list_performers(s.owner.id, s.org.id)
    assert is_integer(account)
    assert {:ok, [%{id: allowed}]} = Ritmica.Organizations.list_branches(account, s.org.id)
    assert allowed == second.id
    assert Ritmica.Catalog.Assignments.assigned?(s.org.id, :performer, person.id, s.branch.id)
    assert Ritmica.Catalog.Assignments.assigned?(s.org.id, :performer, person.id, second.id)
  end

  test "service card distinguishes public alternatives and keeps assignments in a hidden category" do
    s = studio("service-card-visibility")
    public!(s)
    trainer = performer(s, "Первый инструктор")
    conn = staff_conn(s.owner, "booking-alternatives@example.test")
    path = "/panel/companies/#{s.org.id}/network/services?branch=#{s.branch.id}"
    card = path <> "&service_info=#{s.service.id}"

    {:ok, view, _} = live(conn, card)
    assert has_element?(view, "#service-info", "В онлайн-записи участвует один исполнитель.")
    assert has_element?(view, "#service-info a", trainer.name)
    assert has_element?(view, "#service-info", "Свободное время определяется расписанием")

    alternative = performer(s, "Второй инструктор")
    {:ok, view, _} = live(conn, card)
    assert has_element?(view, "#service-info", "Исполнителей в онлайн-записи — 2.")

    assert {:ok, _} =
             Ritmica.Catalog.update_performer(s.owner.id, s.org.id, alternative.id, %{
               booking_visible: false
             })

    {:ok, view, _} = live(conn, card)
    assert has_element?(view, "#service-info", "В онлайн-записи участвует один исполнитель.")

    assert has_element?(
             view,
             "#service-info li",
             alternative.name <> " Сотрудник скрыт в онлайн-записи"
           )

    assert {:ok, _} =
             Ritmica.Catalog.set_branch_visibility(
               s.owner.id,
               s.org.id,
               s.branch.id,
               :category,
               s.service.category_id,
               false
             )

    {:ok, view, _} = live(conn, card)
    assert has_element?(view, "#service-info", "Категория услуги скрыта в этой локации.")
    assert has_element?(view, "#service-info a", trainer.name)
    refute has_element?(view, "#service-info", "Нет действующих назначений исполнителям.")
    refute has_element?(view, "#service-info", "Нет исполнителей для онлайн-записи.")

    local =
      RitmicaWeb.StudioNavigation.path(s.org.id, :services, s.branch.id, %{
        "service_info" => s.service.id
      })

    {:ok, view, _} = live(conn, local)
    assert has_element?(view, "#service-info", "Категория услуги скрыта в этой локации.")
    assert has_element?(view, "#service-info a", trainer.name)

    {:ok, view, _} = live(conn, card <> "&add_service=1")
    refute has_element?(view, "#service-info")
    assert has_element?(view, "#service-create-dialog")
    refute has_element?(view, "#service-create-dialog .service-staff-row")
  end

  test "network catalog access does not disclose assigned staff without catalog permission" do
    s = studio("catalog-only-no-staff")
    public!(s)
    trainer = performer(s, "Закрытое имя исполнителя")
    admin = account("Администратор каталога")
    grant(s.owner, s.org, admin, :admin, [], all_branches: true)

    assert {:ok, :admin} =
             Identity.update_role(
               s.operator.id,
               s.org.id,
               :admin,
               %{"network_catalog" => true, "catalog" => false, "edit_branch" => false},
               :any
             )

    assert {:error, :forbidden} = Ritmica.Access.authorize(admin.id, s.org.id, :catalog)

    assert {:ok, placements} =
             Ritmica.Catalog.service_placements(admin.id, s.org.id, s.service.id, :network)

    assert %{staff_readable: false, people: []} = Map.fetch!(placements, s.branch.id)

    conn = staff_conn(admin, "catalog-only-admin@example.test")

    path =
      "/panel/companies/#{s.org.id}/network/services?branch=#{s.branch.id}&service_info=#{s.service.id}"

    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#service-info h2", s.service.name)
    assert has_element?(view, "#service-info", s.branch.name)
    assert has_element?(view, "#service-info", "Нет доступа к назначениям исполнителей.")
    refute has_element?(view, "#service-info", trainer.name)
    refute has_element?(view, "#service-info .service-location-assignment li")
    refute has_element?(view, "#service-info", "Нет исполнителей для онлайн-записи.")
    refute has_element?(view, "#service-info", "В онлайн-записи участвует один исполнитель.")
    refute has_element?(view, "#service-info .service-location-assignment > strong a")
  end

  test "a readable performer outside working locations has a label without a link" do
    org = %{id: 1, role: :admin, working_branches: [%{id: 2}]}
    attrs = %{kind: :performer, org: org, branch: 3, id: 4, label: "Trainer"}
    html = render_component(&RitmicaWeb.TableLinks.entity/1, attrs)
    assert html =~ "Trainer"
    refute html =~ "href="
    assert render_component(&RitmicaWeb.TableLinks.entity/1, %{attrs | branch: 2}) =~ "/staff/4"
  end

  test "turning off a service in online booking keeps its photo, terms and schedule" do
    s = studio("service-visibility-preserves")
    public!(s)
    trainer = performer(s)
    shift_rule = shift(s, trainer)

    photo = %{
      "data" =>
        "data:image/png;base64," <>
          Base.encode64(File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png"))
    }

    assert {:ok, saved} =
             Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
               price_min_minor: 75000,
               gallery: [photo]
             })

    assert {:ok, [offering]} = Ritmica.Catalog.list_offerings(s.owner.id, s.org.id, s.branch.id)
    conn = staff_conn(s.owner, "booking-service-live@example.test")
    path = "/panel/companies/#{s.org.id}/network/services?service=#{s.service.id}"
    {:ok, view, _} = live(conn, path)
    editor = "#editor-service-#{s.service.id}"

    render_change(form(view, editor, %{"booking_visible" => "false"}))
    assert has_element?(view, editor <> " [role=status]", "Уже действует")
    assert has_element?(view, editor <> " [role=status]", "После сохранения")
    assert {:ok, [%{booking_visible: true}]} = Ritmica.Catalog.list_services(s.owner.id, s.org.id)

    render_submit(form(view, editor, %{"booking_visible" => "false"}))
    refute has_element?(view, editor)

    assert {:ok, [%{booking_visible: false} = updated]} =
             Ritmica.Catalog.list_services(s.owner.id, s.org.id)

    assert updated.gallery == saved.gallery
    assert updated.price_min_minor == saved.price_min_minor

    assert {:ok, [^offering]} = Ritmica.Catalog.list_offerings(s.owner.id, s.org.id, s.branch.id)

    assert {:ok, [rule]} =
             Ritmica.Scheduling.Workdays.list_rules(s.owner.id, s.org.id, s.branch.id, trainer.id)

    assert rule.id == shift_rule.id
  end

  test "one employee form saves profile, work branches and login atomically" do
    s = studio("staff-editor-atomic")
    conn = staff_conn(s.owner, "staff-editor-owner@example.test")
    path = "/panel/companies/#{s.org.id}/network/team?branch=#{s.branch.id}"
    {:ok, view, _} = live(conn, path)
    render_click(element(view, "#add_performer-trigger"))
    editor = "#editor-performer-new"
    render_change(form(view, editor, %{"role" => "performer"}))
    render_change(form(view, editor, %{"access_method" => "password"}))

    photo = File.read!("scripts/demo_assets/sorella/team/01.webp")

    start_supervised!(Ritmica.TestMediaStorage)
    previous_storage = Application.get_env(:ritmica, :media_storage)
    Application.put_env(:ritmica, :media_storage, Ritmica.TestMediaStorage)

    on_exit(fn ->
      if previous_storage,
        do: Application.put_env(:ritmica, :media_storage, previous_storage),
        else: Application.delete_env(:ritmica, :media_storage)
    end)

    uploader = element(view, editor <> " [phx-hook=PhotoUpload]")

    render_hook(uploader, "photo:start", %{
      mime_type: "image/webp",
      size: byte_size(photo),
      crop: %{x: 0, y: 0.1, width: 1, height: 0.8, rotation: 0}
    })

    asset = Repo.get_by!(Ritmica.Media.Asset, organization_id: s.org.id, status: :uploading)

    assert :ok = Ritmica.TestMediaStorage.put(asset.staging_key, photo, "image/webp")
    render_hook(uploader, "photo:confirm", %{"id" => asset.id})

    fields = %{
      "name" => "Елена Орлова",
      "position" => "Тренер",
      "email" => "staff-editor-new@example.test",
      "branch_ids" => [to_string(s.branch.id)],
      "password" => "short"
    }

    render_submit(form(view, editor, fields))
    assert has_element?(view, editor <> " input[name=password][aria-invalid=true]")
    assert {:ok, []} = Ritmica.Catalog.list_performers(s.owner.id, s.org.id)
    render_submit(form(view, editor, %{fields | "password" => "Strong-start-password!"}))
    refute has_element?(view, editor)
    assert {:ok, [person]} = Ritmica.Catalog.list_performers(s.owner.id, s.org.id)
    assert person.position == "Тренер"
    assert is_integer(person.account_id)
    assert is_nil(person.thumbnail_data)
    assert [job] = all_enqueued(worker: Ritmica.Media.Worker)
    assert :ok = Ritmica.Media.Worker.perform(job)
    assert {:ok, [person]} = Ritmica.Catalog.list_performers(s.owner.id, s.org.id)

    assert person.thumbnail_data ==
             "/panel/companies/#{s.org.id}/staff/#{person.id}/photos/#{asset.id}/admin"

    assert get(build_conn(), person.thumbnail_data).status == 404
    foreign = studio("foreign-photo")
    foreign_conn = staff_conn(foreign.owner, "foreign-photo@example.test")
    denied = get(foreign_conn, person.thumbnail_data)
    assert denied.status == 404
    assert Plug.Conn.get_resp_header(denied, "location") == []
    assert Plug.Conn.get_resp_header(denied, "cache-control") == ["private, no-store"]

    assert redirected_to(get(conn, person.thumbnail_data), 302) =~ "https://storage.example/"

    assert {:ok, token} =
             Workplace.password_login(fields["email"], "Strong-start-password!", "staff")

    assert {:ok, %{account_id: account}} = Workplace.authenticate(token, "staff")
    assert account == person.account_id

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/team/#{person.id}?action=edit")

    edit = "#editor-performer-#{person.id}"
    assert has_element?(view, edit <> " input[name=email][value='staff-editor-new@example.test']")

    render_submit(
      form(view, edit, %{
        "email" => "staff-editor-renamed@example.test",
        "password" => "Second-strong-password!"
      })
    )

    refute has_element?(view, edit)

    assert {:ok, token} =
             Workplace.password_login(
               "staff-editor-renamed@example.test",
               "Second-strong-password!",
               "staff"
             )

    assert {:ok, %{account_id: ^account}} = Workplace.authenticate(token, "staff")
    assert {:ok, [updated]} = Ritmica.Catalog.list_performers(s.owner.id, s.org.id)
    assert updated.thumbnail_data == person.thumbnail_data
  end

  test "removing a work branch shows the impact before updating the profile" do
    s = studio("staff-move-branch")
    person = performer(s)
    shift(s, person)

    {:ok, [booking]} =
      Ritmica.Bookings.book(s.owner.id, s.org.id, "staff-branch-review", s.customer.id, [
        %{
          branch_id: s.branch.id,
          performer_id: person.id,
          service_id: s.service.id,
          starts_at: moment(s, ~T[10:00:00])
        }
      ])

    conn = staff_conn(s.owner, "staff-branch-editor@example.test")

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/team/#{person.id}?action=edit")

    editor = "#editor-performer-#{person.id}"
    # Model normal browser submission when every checkbox is unchecked.
    render_submit(element(view, editor), %{"branch_ids" => [""], "name" => "Тренер Петров"})
    assert has_element?(view, editor <> " [role=status] a", "Визит №#{booking}")
    assert Ritmica.Catalog.Assignments.assigned?(s.org.id, :performer, person.id, s.branch.id)
    assert Repo.get!(Ritmica.Catalog.Performer, person.id).name == person.name
    render_submit(form(view, editor))
    refute has_element?(view, editor)
    refute Ritmica.Catalog.Assignments.assigned?(s.org.id, :performer, person.id, s.branch.id)
    assert Repo.get!(Ritmica.Catalog.Performer, person.id).name == "Тренер Петров"
  end

  test "editing a standalone login preserves its work profile choice and branch grants" do
    s = studio("staff-standalone-login")
    person = performer(s)

    {:ok, member} =
      Identity.create_staff(
        s.owner.id,
        s.org.id,
        "standalone@example.test",
        "Мария",
        :admin,
        [s.branch.id],
        "Initial-staff-password!",
        []
      )

    conn = staff_conn(s.owner, "owner-standalone@example.test")

    edit = "#editor-access-#{member.id}"

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/team/members/#{member.id}?action=edit")

    render_submit(form(view, edit, %{"password" => "Replaced-staff-password!"}))
    refute has_element?(view, edit)
    assert {:ok, [%{account_id: nil}]} = Ritmica.Catalog.list_performers(s.owner.id, s.org.id)

    assert {:ok, _} =
             Workplace.password_login(
               "standalone@example.test",
               "Replaced-staff-password!",
               "staff"
             )

    {:ok, view, _} =
      live(conn, "/panel/companies/#{s.org.id}/network/team/members/#{member.id}?action=edit")

    render_change(form(view, edit, %{"role" => "performer"}))
    render_change(form(view, edit, %{"profile_id" => to_string(person.id)}))
    assert has_element?(view, edit <> " input[name=name][value='#{person.name}']")
    render_submit(form(view, edit))
    refute has_element?(view, edit)
    assert {:ok, [profile]} = Ritmica.Catalog.list_performers(s.owner.id, s.org.id)
    assert profile.id == person.id && profile.account_id == member.account_id

    assert {:ok, %{role: :performer}} =
             Ritmica.Access.authorize(member.account_id, s.org.id, :member)
  end

  test "a bulk operation code is tied to its actor and the preview digest" do
    s = studio("bulk-step-up")
    trainer = performer(s)
    shift(s, trainer)

    admin = account("Administrator")
    member = grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:ok, _} = Workplace.provision_address(admin.id, "bulk@example.test")

    alias Ritmica.ShiftCancellations
    actor = admin.id
    org = s.org.id

    assert {:error, :forbidden} =
             ShiftCancellations.preview(actor, org, s.branch.id, trainer.id, s.day)

    assert {:ok, _} = Identity.set_bulk_cancellation_access(s.owner.id, org, member.id, true)
    assert {:ok, preview} = ShiftCancellations.preview(actor, org, s.branch.id, trainer.id, s.day)
    browser = Workplace.random_token()

    assert {:ok, challenge} =
             ShiftCancellations.request_code(
               actor,
               org,
               preview.id,
               preview.digest,
               browser,
               {127, 0, 0, 1}
             )

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{text: body}}
    [code] = Regex.run(~r/\b\d{6}\b/, body)

    assert {:error, :invalid_confirmation} =
             ShiftCancellations.confirm_code(
               actor,
               org,
               preview.id,
               "another-version",
               browser,
               challenge,
               code
             )

    assert {:ok, proof} =
             ShiftCancellations.confirm_code(
               actor,
               org,
               preview.id,
               preview.digest,
               browser,
               challenge,
               code
             )

    assert {:ok, _} = Identity.set_bulk_cancellation_access(s.owner.id, org, member.id, false)

    assert {:error, :forbidden} =
             ShiftCancellations.confirm(actor, org, preview.id, preview.digest, proof)
  end

  test "staff shift editor rejects enclosed and duplicate intervals without replacing the schedule" do
    s = studio("overlapping-workdays")
    person = performer(s)
    original = shift(s, person)
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal?day=#{s.day}"
    conn = staff_conn(s.owner, "overlap-workdays@example.test")

    views =
      for first <- [{"09:00", "20:00"}, {"10:00", "11:00"}] do
        {:ok, view, _} = live(conn, path)
        view |> element("#journal-staff-#{person.id}-#{s.day}-edit") |> render_click()
        assert has_element?(view, "#staff-schedule-dialog")

        view
        |> element("#staff-schedule-dialog button[phx-value-field=shifts]", "Добавить")
        |> render_click()

        {from, to} = first

        view
        |> form("#staff-schedule-dialog form", %{
          "shifts" => %{
            "0" => %{"from" => from, "to" => to},
            "1" => %{"from" => "10:00", "to" => "11:00"}
          }
        })
        |> render_submit()

        assert has_element?(
                 view,
                 "[aria-invalid=true][aria-describedby=staff-shift-conflict][value='11:00']"
               )

        assert has_element?(view, "#staff-shift-conflict", "пересекается")

        assert {:ok, [^original]} =
                 Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)

        view
      end

    result =
      views
      |> List.last()
      |> form("#staff-schedule-dialog form", %{
        "shifts" => %{
          "0" => %{"from" => "09:00", "to" => "10:00"},
          "1" => %{"from" => "10:00", "to" => "11:00"}
        }
      })
      |> render_submit()

    assert {:ok, reopened, _} = follow_redirect(result, conn)
    reopened |> element("#journal-staff-#{person.id}-#{s.day}-edit") |> render_click()
    assert has_element?(reopened, "#staff-schedule-dialog input[value='09:00']")
    assert has_element?(reopened, "#staff-schedule-dialog input[value='11:00']")

    assert {:ok, rules} =
             Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)

    assert rules
           |> Enum.filter(&(&1.day == s.day))
           |> Enum.map(&{&1.starts_at, &1.ends_at})
           |> Enum.sort() == [{~T[09:00:00], ~T[10:00:00]}, {~T[10:00:00], ~T[11:00:00]}]
  end

  test "journal workdays saves several shifts and opens that employee's week" do
    s = studio("sidebar-workdays")
    person = performer(s)
    day = Date.beginning_of_month(s.day)
    next = Date.add(day, 1)
    path = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}/journal"
    {:ok, view, _} = live(staff_conn(s.owner, "workdays@example.test"), "#{path}?day=#{day}")

    view |> element("#journal-staff-#{person.id}-#{day}-add") |> render_click()
    assert has_element?(view, "#staff-schedule-dialog", person.name)

    for date <- [day, next] do
      view |> element("#staff-schedule-dialog button[phx-value-date='#{date}']") |> render_click()
    end

    assert {:error, {:live_redirect, %{to: to}}} =
             view
             |> form("#staff-schedule-dialog form", %{
               "shifts" => %{"0" => %{"from" => "10:00", "to" => "17:00"}}
             })
             |> render_submit()

    assert URI.decode_query(URI.parse(to).query) == %{
             "day" => to_string(day),
             "view" => "week",
             "staff" => to_string(person.id)
           }

    assert {:ok, rows} =
             Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)

    assert Enum.map(rows, &{&1.day, &1.starts_at, &1.ends_at}) |> Enum.sort() ==
             [{day, ~T[10:00:00], ~T[17:00:00]}, {next, ~T[10:00:00], ~T[17:00:00]}]

    assert {:ok, []} =
             Ritmica.Scheduling.add_workdays(
               s.owner.id,
               s.org.id,
               s.branch.id,
               person.id,
               [day, next],
               ~T[10:00:00],
               ~T[17:00:00]
             )

    closed = Date.add(day, 3)
    rule(s, person, %{day: closed, kind: :closed})
    {:ok, rows} = Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)

    assert {:error, :day_unavailable} =
             Ritmica.Scheduling.add_workdays(
               s.owner.id,
               s.org.id,
               s.branch.id,
               person.id,
               [Date.add(day, 2), closed],
               ~T[10:00:00],
               ~T[17:00:00]
             )

    assert {:ok, ^rows} =
             Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, person.id)
  end

  test "the schedule editor hides cancelled recurring break exceptions" do
    s = studio("studio-cancelled-recurring-break")
    trainer = performer(s)
    shift(s, trainer)

    recurring_break =
      rule(s, trainer, %{
        weekday: Date.day_of_week(s.day),
        kind: :break,
        starts_at: ~T[11:00:00],
        ends_at: ~T[11:30:00]
      })

    period = {
      DateTime.to_unix(moment(s, ~T[11:00:00]), :microsecond),
      DateTime.to_unix(moment(s, ~T[11:30:00]), :microsecond)
    }

    assert {:ok, :saved} =
             Ritmica.Scheduling.cancel_break(
               s.owner.id,
               s.org.id,
               s.branch.id,
               trainer.id,
               s.day,
               period
             )

    assert {:ok, rules} =
             Ritmica.Scheduling.list_rules(s.owner.id, s.org.id, s.branch.id, trainer.id)

    assert [exception] = Enum.filter(rules, &(&1.kind == :skip_break))

    path =
      "/panel/companies/#{s.org.id}/settings/schedule?day=#{s.day}&performer=#{trainer.id}"

    assert {:ok, view, _} = live(staff_conn(s.owner, "cancelled-break@example.test"), path)
    assert has_element?(view, "#detail-rule-#{recurring_break.id}", "Перерыв")
    refute has_element?(view, "#detail-rule-#{exception.id}")
  end

  test "studio forms give an invited performer a branch, priced service and available shift" do
    s = studio("stage02-settings")
    org = s.org.id
    branch = s.branch.id
    conn = staff_conn(s.owner, "settings-stage02@example.test")
    root = "/panel/companies/#{org}/settings"

    network_team = "/panel/companies/#{org}/network/team?branch=#{branch}"

    assert {:error, {:live_redirect, %{to: ^network_team}}} =
             live(conn, "#{root}/team?branch=#{branch}")

    assert {:ok, team, _} = live(conn, network_team)

    team |> element("#add_performer-trigger") |> render_click()
    team |> form("#editor-performer-new", %{"name" => "Мария Тренер"}) |> render_submit()
    assert render(team) =~ "Мария Тренер"

    assert {:ok, [trainer]} = Ritmica.Catalog.list_performers(s.owner.id, org)

    {:ok, team, _} =
      live(conn, "/panel/companies/#{org}/network/team/#{trainer.id}?action=edit")

    assignment = "#editor-performer-#{trainer.id}"
    team |> form(assignment, %{"branch_ids" => [to_string(branch)]}) |> render_submit()

    refute has_element?(team, assignment)

    invitation = %{
      "role" => "performer",
      "name" => "Мария Тренер",
      "email" => "trainer-stage02@example.test",
      "branch_ids" => [to_string(branch)]
    }

    refute has_element?(team, "#invite_staff-trigger")
    refute has_element?(team, "#create_staff-trigger")

    {:ok, roles, _} =
      live(
        Ritmica.WorkplaceFixtures.operator_visit_conn(s, "role-visit@example.test"),
        "/panel/companies/#{org}/network/team/roles?branch=#{branch}"
      )

    refute has_element?(roles, "#invite_staff-trigger")
    refute render(roles) =~ "Назначения ролей"

    {:ok, team, _} =
      live(conn, "/panel/companies/#{org}/network/team/#{trainer.id}?action=edit")

    team |> form(assignment, %{"role" => "performer"}) |> render_change()
    team |> form(assignment, invitation) |> render_submit()
    assert render(team) =~ "Ожидает принятия"

    {:ok, team, _} =
      live(conn, "/panel/companies/#{org}/network/team/#{trainer.id}?action=edit")

    refute has_element?(team, assignment <> " input[name=email]")

    assert [_] =
             Enum.filter(all_enqueued(worker: Mail.Worker), fn job ->
               Repo.get!(Mail.SystemDelivery, job.args["delivery_id"]).system_purpose ==
                 "workplace_invite"
             end)

    assert {:ok, [%{account_id: nil}]} = Ritmica.Catalog.list_performers(s.owner.id, org)

    job =
      Enum.find(all_enqueued(worker: Mail.Worker), fn job ->
        delivery = Ritmica.Repo.get!(Ritmica.Mail.SystemDelivery, job.args["delivery_id"])
        delivery.system_purpose == "workplace_invite" && delivery.status == "pending"
      end)

    assert :ok = Mail.Worker.perform(job)
    assert_receive {:work_mail, %{address: "trainer-stage02@example.test", text: invitation}}
    [_, token] = Regex.run(~r/\?token=([\w-]+)/, invitation)

    assert {:ok, linked} =
             Workplace.find_or_provision("trainer-stage02@example.test", "Мария Тренер")

    assert {:ok, %{role: :performer}} = Identity.accept_invitation(linked, token)
    assert {:ok, [%{account_id: ^linked}]} = Ritmica.Catalog.list_performers(s.owner.id, org)

    assert {:ok, categories_view, _} =
             live(conn, "/panel/companies/#{org}/network/services/categories")

    refute has_element?(categories_view, "dialog")
    render_click(element(categories_view, "#add_category-trigger"))
    render_submit(form(categories_view, "#editor-category-new", %{name: "Разминка"}))
    refute has_element?(categories_view, "dialog")
    assert has_element?(categories_view, "#category-order strong", "Разминка")

    category =
      Ritmica.Repo.get_by!(Ritmica.Catalog.Category, organization_id: org, name: "Разминка")

    render_click(element(categories_view, "#edit-category-#{category.id}"))
    render_submit(form(categories_view, "#editor-category-#{category.id}", %{name: "Подготовка"}))
    assert has_element?(categories_view, "#category-order strong", "Подготовка")
    first = List.first(elem(Ritmica.Catalog.list_categories(s.owner.id, org), 1))

    refute has_element?(categories_view, "[data-category-grip]")
    move = %{"source" => to_string(category.id), "target" => to_string(first.id)}
    render_click(categories_view, "move-category", move)
    assert {:ok, [^first | _]} = Ritmica.Catalog.list_categories(s.owner.id, org)
    {:ok, local_categories, _} = live(conn, "#{root}/categories?branch=#{branch}")
    assert has_element?(local_categories, "#category-#{category.id} [data-category-grip]")
    render_hook(element(local_categories, "#category-order"), "move-category", move)

    assert has_element?(
             local_categories,
             "#category-order > li:first-child#category-#{category.id}"
           )

    assert {:ok, [^first | _]} = Ritmica.Catalog.list_categories(s.owner.id, org)
    visibility = "#visibility-category-#{category.id}"
    render_click(element(local_categories, visibility))
    assert has_element?(local_categories, visibility, "Включить в этой локации")
    render_click(element(local_categories, visibility))
    assert has_element?(local_categories, visibility, "Отключить в этой локации")
    assert {:ok, service_view, _} = live(conn, "/panel/companies/#{org}/network/services")

    local_service_path = RitmicaWeb.StudioNavigation.path(org, "services", branch)

    assert has_element?(
             service_view,
             "#work-sidebar-nav [aria-label='Услуги'].work-nav-disclosure details[open] + div a[aria-current=page][href='#{local_service_path}']",
             "Услуги"
           )

    refute has_element?(service_view, "#work-sidebar-nav a[href*='/network/services']")
    refute has_element?(service_view, "#add_category-trigger")
    render_click(element(service_view, "#add_service-trigger"))
    create = "#editor-service-new"
    render_change(form(service_view, create, %{category_id: "new"}))

    attrs = %{
      category_id: "new",
      category_name: "Растяжка",
      name: "Мягкая растяжка",
      duration_hours: "0",
      duration_part: "0",
      price_min: "500"
    }

    render_submit(form(service_view, create, attrs))
    assert has_element?(service_view, "dialog [role=alert]")
    refute Ritmica.Repo.get_by(Ritmica.Catalog.Category, organization_id: org, name: "Растяжка")

    render_submit(
      form(service_view, create, %{attrs | category_name: "Подготовка", duration_part: "30"})
    )

    assert has_element?(service_view, "dialog [role=alert]", "Значение уже используется.")
    render_submit(form(service_view, create, %{attrs | duration_part: "30"}))
    refute has_element?(service_view, "dialog")
    assert has_element?(service_view, ".studio-catalog-group li", "Мягкая растяжка")
    render_click(element(service_view, "#edit-service-#{s.service.id}"))

    render_submit(
      form(service_view, "#editor-service-#{s.service.id}", %{category_id: to_string(category.id)})
    )

    assert Ritmica.Repo.reload!(s.service).category_id == category.id
    render_click(element(service_view, "#edit-service-#{s.service.id}"))
    assignment = "#editor-service-#{s.service.id}"
    service_view |> form(assignment, %{"branch_ids" => [to_string(branch)]}) |> render_submit()
    refute has_element?(service_view, "#service-edit-dialog")

    assert {:ok, services, _} = live(conn, "#{root}/services")

    refute has_element?(services, "#editor-offering-new")
    visibility = "#visibility-service-#{s.service.id}"
    render_click(element(services, visibility))
    assert has_element?(services, visibility, "Включить в этой локации")
    render_click(element(services, visibility))
    assert has_element?(services, visibility, "Отключить в этой локации")

    render_click(element(service_view, "#edit-service-#{s.service.id}"))
    key = "#{branch}-#{trainer.id}"
    render_change(form(service_view, assignment, %{"staff_picker" => key}))
    render_submit(form(service_view, assignment, %{"staff" => %{key => %{"price" => "1250,50"}}}))

    assert %{price_minor: 125_050} =
             Repo.get_by!(Ritmica.Catalog.Offering, service_id: s.service.id)

    assert {:ok, schedule, _} = live(conn, "#{root}/schedule?day=#{s.day}")

    schedule
    |> form("#editor-schedule-rule-new", %{
      "kind" => "shift",
      "day" => to_string(s.day),
      "starts_at" => "09:00",
      "ends_at" => "12:00"
    })
    |> render_submit()

    assert render(schedule) =~ "09:00"

    assert schedule
           |> form("#studio-availability", %{"service" => to_string(s.service.id)})
           |> render_submit() =~ "09:15"

    another = studio("stage02-scope")

    assert {:ok, blocked, html} =
             live(conn, "/panel/companies/#{another.org.id}/settings/team")

    assert html =~ "Нет доступа"
    refute has_element?(blocked, "form#editor-performer-new")
  end

  test "offering validation and successful writes stay with the selected service" do
    s = studio("offer-isolation")
    trainer = performer(s)

    [first, other] =
      for name <- ["Pilates local", "Stretching local"] do
        {:ok, local_service} =
          Ritmica.Catalog.save_branch_item(
            s.owner.id,
            s.org.id,
            s.branch.id,
            Ritmica.Catalog.Service,
            nil,
            %{name: name, duration_minutes: 30},
            :new
          )

        offer(%{s | service: local_service}, trainer, s.branch)
      end

    root = "/panel/companies/#{s.org.id}/settings/services"
    {:ok, view, _} = live(staff_conn(s.owner, "offer-isolation@example.test"), root)

    shared = Repo.get_by!(Ritmica.Catalog.Offering, service_id: s.service.id)
    refute has_element?(view, "#editor-offering-#{shared.id}")

    refute has_element?(
             view,
             "#editor-offering-new [name=service_id] option[value='#{s.service.id}']"
           )

    render_submit(element(view, "#editor-offering-new"), %{
      "service_id" => to_string(s.service.id),
      "performer_id" => to_string(trainer.id),
      "price" => "3000",
      "currency" => "RUB"
    })

    assert Repo.reload!(shared) == shared

    first_form = "#editor-offering-#{first.id}"
    second_form = "#editor-offering-#{other.id}"
    view |> form(first_form, %{"price" => "12,345"}) |> render_submit()

    assert has_element?(
             view,
             first_form <> " input[name=price][value='12,345'][aria-invalid=true]"
           )

    refute has_element?(view, second_form <> " input[name=price][aria-invalid=true]")
    assert Repo.reload!(first).price_minor == 150_000

    view |> form(second_form, %{"price" => "2100,50"}) |> render_submit()
    assert render(view) =~ "2100,50 RUB"

    assert has_element?(
             view,
             first_form <> " input[name=price][value='12,345'][aria-invalid=true]"
           )

    view |> form(first_form, %{"price" => "1750,40"}) |> render_submit()
    assert render(view) =~ "1750,40 RUB"
    assert Repo.reload!(first).price_minor == 175_040
    assert Repo.reload!(other).price_minor == 210_050
  end

  test "settings opens from a single sidebar link and lists sections for the selected role" do
    s = studio("settings-directory")
    branch = add_branch(s)
    admin = account("Desk")
    grant(s.owner, s.org, admin, :admin, [branch])
    root = "/panel/companies/#{s.org.id}/settings"
    query = "?branch=#{branch.id}"
    owner_conn = staff_conn(s.owner, "directory-owner@example.test")
    admin_conn = staff_conn(admin, "directory-admin@example.test")

    assert {:ok, services, _} = live(owner_conn, root <> "/services" <> query)
    sidebar_link = ~s(#work-sidebar-nav .work-nav-group > a[href="#{root}#{query}"])
    assert has_element?(services, sidebar_link, "Настройки")

    assert has_element?(
             services,
             ~s(#work-sidebar-nav details[open] + div a[aria-current=page][href="#{root}/services#{query}"]),
             "Услуги"
           )

    assert has_element?(
             services,
             ~s(#work-sidebar-nav details[open] + div a[href="#{root}/categories#{query}"]),
             "Категории"
           )

    assert {:ok, directory, _} =
             services |> element(sidebar_link) |> render_click() |> follow_redirect(owner_conn)

    assert has_element?(directory, ~s(main nav a[href="#{root}/locations#{query}"]))

    assert {:ok, history, _} =
             directory
             |> element("main .studio-settings-grid a", "История изменений")
             |> render_click()
             |> follow_redirect(owner_conn)

    assert has_element?(history, "h1", "Служебные настройки")
    assert has_element?(history, "#audit-filter")
    refute has_element?(history, "#work-sidebar-nav", "Операции")

    refute has_element?(history, "header .work-back-link")

    assert {:ok, directory, _} =
             history
             |> element(sidebar_link)
             |> render_click()
             |> follow_redirect(owner_conn)

    assert {:ok, restricted, _} = live(admin_conn, root <> "/service" <> query)
    refute has_element?(restricted, "#audit-filter")

    refute has_element?(directory, ~s(main nav a[href*="/team/roles"]))

    for {section, title} <- [{"team", "Настройки команды"}] do
      {:ok, entry, _} = live(owner_conn, root <> query)

      selector =
        ~s(main nav a[href="/panel/companies/#{s.org.id}/network/#{section}#{query}"])

      assert {:ok, team, _} =
               entry |> element(selector) |> render_click() |> follow_redirect(owner_conn)

      assert has_element?(team, "h1", title)
    end

    for section <- ~w(rules schedule services categories) do
      refute has_element?(directory, ~s(main nav a[href="#{root}/#{section}#{query}"]))
    end

    for label <- ["Касса и платежи", "Онлайн-запись", "Управление компанией"] do
      refute has_element?(directory, "main a", label)
    end

    assert {:ok, rules, _} =
             directory
             |> element(~s(main nav a[href="#{root}/locations#{query}"]))
             |> render_click()
             |> follow_redirect(owner_conn)

    back_link = ~s(header a[href="#{root}#{query}"])

    assert has_element?(rules, back_link <> ~s(.settings-back[aria-label="Все настройки"]))

    assert {:ok, returned, _} =
             rules
             |> element(sidebar_link)
             |> render_click()
             |> follow_redirect(owner_conn)

    assert has_element?(returned, "main nav", "Моя локация")
    refute has_element?(returned, back_link)

    assert {:ok, limited, _} = live(admin_conn, root <> query)
    refute has_element?(limited, ~s(main nav a[href="#{root}/schedule#{query}"]))
    refute has_element?(limited, "main nav a:nth-of-type(2)")
    refute has_element?(limited, "main h2", "Моя локация")
    refute has_element?(limited, "main a[href*='/network/team']")
  end

  test "leaving settings drops the current draft and direct URLs enforce branch grants" do
    s = studio("studio-draft-scope")
    second = add_branch(s)
    trainer = performer(s)
    admin = account("Desk")
    grant(s.owner, s.org, admin, :admin, [s.branch])

    settings = "/panel/companies/#{s.org.id}/settings"
    visible = "/panel/companies/#{s.org.id}/locations/#{s.branch.id}"
    hidden = "/panel/companies/#{s.org.id}/locations/#{second.id}"
    owner_conn = staff_conn(s.owner, "settings-owner-draft@example.test")
    admin_conn = staff_conn(admin, "settings-admin-draft@example.test")

    assert {:ok, view, _} = live(owner_conn, settings <> "/locations")
    branch_form = "#editor-branch-#{s.branch.id}"

    view |> form(branch_form, %{"name" => "Незавершённый черновик"}) |> render_change()
    assert has_element?(view, branch_form <> " input[name=name][value='Незавершённый черновик']")
    assert render_patch(view, settings <> "/services") =~ "Услуги"
    assert render_patch(view, settings <> "/locations") =~ "Настройки локации"
    refute has_element?(view, "#editor-organization-new")
    refute has_element?(view, "#editor-branch-#{second.id}")
    assert has_element?(view, branch_form <> " input[name=name][value='Main']")
    assert Repo.reload!(s.branch).name == "Main"

    assert {:ok, _, html} = live(admin_conn, visible <> "/staff/#{trainer.id}")
    assert html =~ trainer.name
    assert {:ok, _, html} = live(admin_conn, visible <> "/work-schedule")
    assert html =~ "График работы"
    assert {:ok, _, html} = live(admin_conn, hidden <> "/work-schedule")
    assert html =~ "График недоступен."
    assert {:ok, _, html} = live(admin_conn, settings <> "/schedule?branch=#{second.id}")
    assert html =~ "Выбранный объект недоступен."
  end

  test "booking settings explain the horizon and link to financial refund rules" do
    alias Ritmica.{Organizations, Payments}
    alias Ritmica.Payments.Policy

    previous = Application.get_env(:ritmica, :payment_adapters)
    Application.put_env(:ritmica, :payment_adapters, %{"fixture" => __MODULE__})

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :payment_adapters, previous),
        else: Application.delete_env(:ritmica, :payment_adapters)
    end)

    s = studio("studio-payment-rules")
    org = s.org.id
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:payments])

    assert {:ok, store} =
             Payments.register_store(s.operator.id, org, %{
               provider: "fixture",
               account_ref: "970021",
               mode: :test,
               secret_ref: "RITMICA_PAYMENT_SECRET_TEST"
             })

    policy =
      Repo.insert!(%Policy{
        organization_id: org,
        service_id: s.service.id,
        store_id: store.id,
        late_refund_percent: 0,
        no_show_refund_percent: 0
      })

    path =
      "/panel/companies/#{org}/online-booking/availability?branch=#{s.branch.id}&via=settings"

    conn = staff_conn(s.owner, "payment-rules@example.test")

    assert {:error, {:live_redirect, %{to: ^path}}} =
             live(conn, "/panel/companies/#{org}/settings/rules?branch=#{s.branch.id}")

    assert {:ok, local, _} = live(conn, path)
    selector = "#editor-payment-policy-#{policy.id}"
    refute has_element?(local, selector)
    assert has_element?(local, "a[href*='/network/payments']", "Настройки")

    refute has_element?(local, "main a", "Управлять правилами оплаты в компании")

    assert has_element?(
             local,
             "input[name=booking_horizon_days][aria-describedby=booking_horizon_days-hint-#{s.branch.id}]"
           )

    assert has_element?(local, "#booking_horizon_days-hint-#{s.branch.id}", "только сегодня")

    assert {:ok, view, _} =
             live(conn, "/panel/companies/#{org}/network/payments?branch=#{s.branch.id}")

    assert has_element?(local, "input[name=cancellation_notice_minutes]")
    refute has_element?(view, "input[name=booking_step_minutes]")

    refute has_element?(view, "input[name=cancellation_notice_minutes]")

    local
    |> form("#editor-availability-#{s.branch.id}", %{"cancellation_notice_minutes" => "90"})
    |> render_submit()

    assert Repo.reload!(s.branch).cancellation_notice_minutes == 90

    view
    |> form(selector, %{"late_refund_percent" => "55", "no_show_refund_percent" => "25"})
    |> render_submit()

    assert render(view) =~ "Сохранено."
    assert %{late_refund_percent: 55, no_show_refund_percent: 25} = Repo.reload!(policy)

    {:ok, _} = Payments.set_store_active(s.operator.id, org, store.id, true)

    {:ok, _} =
      Ritmica.Catalog.update_service(s.owner.id, org, s.service.id, %{
        payment_modes: ["online", "onsite"]
      })

    prepayment =
      "/panel/companies/#{org}/settings/prepayment?branch=#{s.branch.id}&detail=#{s.service.id}"

    {:ok, payment, _} = live(conn, prepayment)
    refute has_element?(payment, "#finance-policy [name='values[late]']")

    render_submit(element(payment, "#finance-policy"), %{
      "values" => %{"enabled" => "on", "late" => "0", "no_show" => "0"}
    })

    assert render(payment) =~ "Операция сохранена."
    assert Repo.reload!(s.service).prepayment_required
    assert %{late_refund_percent: 55, no_show_refund_percent: 25} = Repo.reload!(policy)

    render_submit(element(payment, "#finance-policy"), %{"values" => %{"enabled" => "off"}})
    refute Repo.reload!(s.service).prepayment_required
    refute Repo.get(Policy, policy.id)
  end

  test "confirmation recalculates an occupied shift and requires a new challenge when the plan changes" do
    s = studio("stage02-shift")
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, [_]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "first", s.customer.id, [
               selection(s, moment(s, ~T[10:00:00]), trainer)
             ])

    email = "shift-stage02@example.test"
    conn = staff_conn(s.owner, email)
    path = "/panel/companies/#{s.org.id}/settings/schedule?day=#{s.day}"
    assert {:ok, view, _} = live(conn, path)
    assert render_click(element(view, "[phx-click=preview-shift]")) =~ "Индивидуальные визиты 1"
    preview_url = assert_patch(view)
    refute preview_url == path
    assert {:ok, resumed, _} = live(conn, preview_url)

    age_workplace_challenges(s.owner.id)
    assert render_click(element(resumed, "[phx-click=request-shift-code]")) =~ "Код отправлен"
    code = shift_code(email)

    assert {:ok, [_]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "another", s.customer.id, [
               selection(s, moment(s, ~T[12:00:00]), trainer)
             ])

    assert resumed
           |> form("[phx-submit=confirm-shift]", %{"phrase" => "Снять смену: 1", "code" => code})
           |> render_submit() =~
             "Состав смены изменился"

    assert render(resumed) =~ "Индивидуальные визиты 2"
    refute has_element?(resumed, "input[name=code]")

    age_workplace_challenges(s.owner.id)
    assert render_click(element(resumed, "[phx-click=request-shift-code]")) =~ "Код отправлен"
    fresh = shift_code(email)

    assert resumed
           |> form("[phx-submit=confirm-shift]", %{
             "phrase" => "Снять смену: 2",
             "code" => fresh
           })
           |> render_submit() =~
             "Ход операции"

    assert has_element?(resumed, "button", "Обновить ход операции")
  end
end
