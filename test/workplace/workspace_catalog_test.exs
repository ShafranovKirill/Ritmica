defmodule Ritmica.WorkspaceCatalogTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.TestFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.{Bookings, Catalog, Customers, Identity, Organizations, Payments, Scheduling}
  alias Ritmica.Catalog.{Assignments, Service}
  alias Ritmica.Scheduling.{Booking, Journal, Offers}
  alias RitmicaWeb.{NetworkWorkspace, StudioNavigation}

  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "service pass links are fetched once for the current company" do
    s = studio("batch-passes")

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :passes_and_gift_cards])

    for n <- 0..30 do
      if n > 0 do
        assert {:ok, _} =
                 Catalog.create_service(s.owner.id, s.org.id, %{
                   name: "Pass #{n}",
                   duration_minutes: 30,
                   payment_modes: ["pass"]
                 })
      end

      if n in [0, 1, 10, 30] do
        {{:ok, services}, _, queries} =
          Ritmica.QueryProbe.capture(
            fn -> Catalog.list_services(s.owner.id, s.org.id, with_photos: true) end,
            self()
          )

        assert length(services) == n + 1
        assert Enum.all?(services, &(&1.pass_type_ids == []))
        assert length(queries) <= 9
        assert Enum.count(queries, &String.contains?(&1.sql, "service_pass_types")) == min(n, 1)
      end
    end
  end

  test "pass links and active-pass-only settings use the current studio even for identical IDs" do
    left = provisioned_studio("pass-left")
    right = provisioned_studio("pass-right")
    assert left.service.id == right.service.id
    a = left.owner.id
    o = left.org.id

    {:ok, _} =
      Organizations.set_blocks(left.operator.id, o, [:passes_and_gift_cards, :group_classes])

    types =
      for n <- 1..2 do
        {:ok, [type]} =
          Ritmica.BenefitTypes.create(
            a,
            o,
            "type#{n}",
            %{kind: :pass, name: "Pass #{n}", currency: "RUB"},
            %{visits: 2}
          )

        type
      end

    {:ok, _} =
      Catalog.update_service(a, o, left.service.id, %{
        service_type: "group",
        capacity: 4,
        active_pass_only: true,
        pass_type_ids: Enum.reverse(types)
      })

    assert {:ok, [%{pass_type_ids: ^types}]} = Catalog.list_services(a, o)
    assert {:ok, [%{pass_type_ids: []}]} = Catalog.list_services(right.owner.id, right.org.id)

    assert {:ok, %{allowed: false, types: ^types}} =
             Ritmica.OrganizationStorage.run(o, fn ->
               {:ok, Catalog.PassTerms.for_services(o, [left.service.id])[left.service.id]}
             end)
  end

  test "team filters before fetching photos and keeps tied names in ID order" do
    s = studio("filtered-team")
    branch = add_branch(s)
    first = performer(s, "Тёзка", branch)
    second = performer(s, "Тёзка", branch)
    performer(s, "Тёзка")

    filters = %{
      "team_q" => "ТЁЗ",
      "team_role" => "none",
      "team_status" => "active",
      branch_id: branch.id
    }

    load = fn actor ->
      Ritmica.TeamDirectory.load(actor, s.org.id, [s.branch, branch], filters)
    end

    {{:ok, %{team_rows: rows}}, _, qs} =
      Ritmica.QueryProbe.capture(fn -> load.(s.owner.id) end, self())

    assert Enum.map(rows, & &1.id) == [first.id, second.id]
    assert Enum.count(qs, &(&1.rows == 2 and String.contains?(&1.sql, "thumbnail_data"))) == 1
    assert {:error, :forbidden} = load.(account().id)
  end

  test "directory keeps the selected gallery outside the search and batches ten locations" do
    s = studio("service-directory")

    read = fn selected ->
      Catalog.service_directory(s.owner.id, s.org.id, :network, %{
        category: nil,
        query: "missing",
        selected: selected,
        location: nil
      })
    end

    {{:ok, %{filtered: [], services: []}}, _, queries} =
      Ritmica.QueryProbe.capture(fn -> read.([]) end, self())

    refute Enum.any?(queries, &String.contains?(&1.sql, "gallery"))
    assert {:ok, %{filtered: [], services: [selected]}} = read.([s.service.id])
    assert selected.id == s.service.id
    p = performer(s)

    for count <- [1, 10] do
      if count == 10 do
        for n <- 2..10 do
          branch = add_branch(s, "Branch #{n}")
          {:ok, _} = Catalog.assign_performer(s.owner.id, s.org.id, branch.id, p.id)
        end
      end

      {{:ok, staff}, _, queries} =
        Ritmica.QueryProbe.capture(
          fn -> Catalog.directory_staff(s.owner.id, s.org.id) end,
          self()
        )

      assert map_size(staff) == count
      assert Enum.count(queries, &String.contains?(&1.sql, "performer_branches")) == 1
    end
  end

  test "workspace directories render stored service and team photos" do
    s = studio("workspace-photos")
    org = s.org.id
    actor = s.owner.id
    person = performer(s)

    photo =
      "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACAQMAAABIeJ9nAAAAA1BMVEXVsJVImANyAAAADElEQVQI12NgYGAAAAAEAAEnNCcKAAAAAElFTkSuQmCC"

    assert {:ok, _} = Catalog.update_service(actor, org, s.service.id, %{photo_data: photo})
    assert {:ok, updated} = Catalog.update_performer(actor, org, person.id, %{photo_data: photo})
    assert "data:image/webp;base64," <> _ = updated.thumbnail_data

    conn = staff_conn(s.owner, "workspace-photos-owner@example.test")
    assert {:ok, network, _} = live(conn, NetworkWorkspace.path(org, :services, nil))
    assert {:ok, branch, _} = live(conn, StudioNavigation.path(org, "services", s.branch.id))
    assert {:ok, team, _} = live(conn, NetworkWorkspace.path(org, :team, nil))

    for view <- [network, branch] do
      assert has_element?(view, "#detail-service-#{s.service.id} img[src='#{photo}']")
    end

    assert has_element?(team, ".staff-avatar img[src='#{updated.thumbnail_data}']")

    path = RitmicaWeb.StaffAvatar.path(org, s.branch.id, person.id)
    response = get(conn, path)
    assert response.status == 200

    assert "data:image/webp;base64," <> Base.encode64(response.resp_body) ==
             updated.thumbnail_data

    [tag] = Plug.Conn.get_resp_header(response, "etag")

    assert response
           |> recycle()
           |> Plug.Conn.put_req_header("if-none-match", tag)
           |> get(path)
           |> response(304) == ""

    assert get(build_conn(), path).status == 404
    other_branch = add_branch(s, "West")
    assert get(conn, RitmicaWeb.StaffAvatar.path(org, other_branch.id, person.id)).status == 404
  end

  test "a network edit of branch-specific terms preserves the other branch and booked financial terms" do
    s = studio("workspace-shared-terms")
    org = s.org.id
    owner = s.owner.id
    second = add_branch(s)
    other = %{s | branch: second}
    trainer = performer(s)
    a_offer = Repo.get_by!(Catalog.Offering, organization_id: org, branch_id: s.branch.id)

    b_offer =
      offer(s, trainer, second, %{price_minor: 180_000, public: true, duration_minutes: 45})

    shift(s, trainer)
    shift(s, trainer, %{}, second)

    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:online_booking, :payments])
    {:ok, _} = Organizations.set_catalog_public(s.operator.id, org, true)

    {:ok, b_customer} =
      Customers.create(owner, org, second.id, %{name: "Local", phone: "+79991234568"})

    {:ok, [historic]} =
      Bookings.book(owner, org, "before-edit", s.customer.id, [
        selection(s, moment(s, ~T[09:00:00]), trainer)
      ])

    {:ok, %{status: :succeeded}} = Payments.charge(owner, org, "historic-cash", [historic], :cash)
    conn = staff_conn(s.owner, "workspace-shared-owner@example.test")
    local_path = StudioNavigation.path(org, "services", s.branch.id)

    assert {:ok, local, _} = live(conn, local_path)
    refute has_element?(local, "#editor-service-#{s.service.id}")

    assert {:ok, network, _} =
             local
             |> element("#detail-service-#{s.service.id} a", "Изменить в сети")
             |> render_click()
             |> follow_redirect(conn)

    refute has_element?(network, "#editor-offering-#{a_offer.id}")

    assert has_element?(network, "#service-edit-dialog #editor-service-#{s.service.id}")

    network
    |> form("#editor-service-#{s.service.id}", %{
      "name" => "Общий пилатес",
      "staff" => %{"#{s.branch.id}-#{trainer.id}" => %{"price" => "1700"}}
    })
    |> render_submit()

    assert {:ok, local, html} = live(conn, local_path)
    assert html =~ "Общий пилатес"
    refute has_element?(local, "#editor-offering-#{a_offer.id}")
    assert Repo.reload!(a_offer).price_minor == 170_000
    {:ok, direct, _} = live(conn, local_path <> "&service=#{s.service.id}")
    refute has_element?(direct, "#service-edit-dialog")

    assert {:ok, _, second_html} = live(conn, StudioNavigation.path(org, "services", second.id))
    assert second_html =~ "Общий пилатес"
    assert second_html =~ "Отключить в этой локации"
    assert Repo.reload!(b_offer) == b_offer

    {:ok, [a_id]} =
      Bookings.book(owner, org, "after-edit-a", s.customer.id, [
        selection(s, moment(s, ~T[13:00:00]), trainer)
      ])

    {:ok, [b_id]} =
      Bookings.book(owner, org, "after-edit-b", b_customer.id, [
        selection(other, moment(other, ~T[17:00:00]), trainer)
      ])

    assert %{price_minor: 150_000, terms: %{"duration_minutes" => 30}} =
             Repo.get!(Booking, historic)

    for {id, branch, price, duration, customer} <- [
          {a_id, s.branch.id, 170_000, 30, s.customer.id},
          {b_id, second.id, 180_000, 45, b_customer.id}
        ] do
      assert %{
               branch_id: ^branch,
               performer_id: performer,
               price_minor: ^price,
               customer_id: ^customer,
               terms: %{"duration_minutes" => ^duration}
             } = Repo.get!(Booking, id)

      assert performer == trainer.id
      assert {:ok, %{status: :succeeded}} = Payments.charge(owner, org, "cash-#{id}", [id], :cash)

      assert {:ok,
              [%{share: %{amount_minor: ^price}, payment: %{kind: :cash, status: :succeeded}}]} =
               Payments.booking_details(owner, org, id)
    end

    render_click(element(network, "#edit-service-#{s.service.id}"))
    form_id = "#editor-service-#{s.service.id}"
    row_key = "#{s.branch.id}-#{trainer.id}"

    render_submit(
      form(network, form_id, %{"staff" => %{row_key => %{"currency" => "EUR", "public" => false}}})
    )

    assert %{currency: "EUR", public: false} = Repo.reload!(a_offer)
    assert Repo.reload!(b_offer) == b_offer

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:payments])

    {:ok, offline, _} =
      live(conn, NetworkWorkspace.path(org, :services, second.id, %{"service" => s.service.id}))

    refute has_element?(offline, form_id <> " input[role=switch][name$='[public]']")

    render_submit(
      form(offline, form_id, %{"staff" => %{"#{second.id}-#{trainer.id}" => %{"price" => "1950"}}})
    )

    assert %{price_minor: 195_000, public: true} = Repo.reload!(b_offer)
  end

  test "withdrawal requires a current review, removes only local availability and keeps source work accessible" do
    s = studio("workspace-withdraw")
    org = s.org.id
    owner = s.owner.id
    a = s.branch.id
    b = add_branch(s)
    trainer = performer(s)
    offer(s, trainer, b)
    shift(s, trainer)
    shift(s, trainer, %{}, b)
    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:online_booking, :group_classes])
    {:ok, _} = Organizations.set_catalog_public(s.operator.id, org, true)
    %{sessions: [group]} = series(s, trainer, [moment(s, ~T[16:00:00])])

    first = selection(s, moment(s, ~T[10:00:00]), trainer)
    later = selection(s, moment(s, ~T[12:00:00]), trainer)
    {:ok, [visit]} = Bookings.book(owner, org, "first", s.customer.id, [first])
    conn = staff_conn(s.owner, "workspace-withdraw-owner@example.test")
    {:ok, view, _} = live(conn, NetworkWorkspace.path(org, :services, nil))
    render_click(element(view, "#edit-service-#{s.service.id}"))
    editor = "#editor-service-#{s.service.id}"
    params = %{"branch_ids" => [to_string(b.id)], "name" => "Только во втором локации"}

    assert view |> form(editor, params) |> render_submit() =~ "требующие внимания"
    assert has_element?(view, "#{editor} a[href*='/visits/#{visit}']")
    assert has_element?(view, "#{editor} a[href*='session=#{group.id}']")
    assert Assignments.assigned?(org, :service, s.service.id, a)
    assert Repo.reload!(s.service).name == s.service.name

    {:ok, [later_visit]} = Bookings.book(owner, org, "after-preview", s.customer.id, [later])
    assert view |> form(editor) |> render_submit() =~ "Назначения или записи изменились"
    assert view |> form(editor, params) |> render_submit() =~ "требующие внимания"
    reserved = [Repo.reload!(group), Repo.get!(Booking, visit), Repo.get!(Booking, later_visit)]
    assert Enum.all?(reserved, & &1.space_id)
    assert has_element?(view, "#{editor} a[href*='/visits/#{later_visit}']")
    view |> form(editor) |> render_submit()

    assert render(view) =~ "Услуга недоступна в этой локации"
    assert Enum.map(reserved, &Repo.reload!/1) == reserved
    assert Assignments.assigned?(org, :service, s.service.id, a)
    assert Repo.reload!(s.service).name == s.service.name

    # Legacy appointments without reservations can still be reviewed and retained.
    for row <- [group, Repo.get!(Booking, visit), Repo.get!(Booking, later_visit)] do
      Repo.update!(Ecto.Changeset.change(row, space_id: nil))
    end

    assert view |> form(editor, params) |> render_submit() =~ "требующие внимания"
    view |> form(editor) |> render_submit()
    assert render(view) =~ "Сохранено."
    assert Repo.reload!(s.service).name == params["name"]
    assert {:ok, %{offerings: [%{branch: %{id: branch}}]}} = Catalog.public_catalog(s.org.slug)
    assert branch == b.id
    assert [] == Offers.for_service(s.branch, s.service.id, trainer.id, :system)
    assert [_] = Offers.for_service(b, s.service.id, trainer.id, :system)

    assert {:ok, %{id: ^visit}} =
             Ritmica.Access.run(owner, org, :member, &Journal.note_target(&1, visit))

    assert {:ok, %{session: %{id: group_id}}} = Scheduling.Groups.session(owner, org, a, group.id)
    assert group_id == group.id

    assert {:error, {:unavailable, [_]}} =
             Bookings.book(owner, org, "after-withdrawal", s.customer.id, [
               selection(s, moment(s, ~T[14:00:00]), trainer)
             ])

    service = Repo.get!(Service, s.service.id)

    render_click(element(view, "#edit-service-#{service.id}"))
    targets = %{"branch_ids" => Enum.map([a, b.id], &to_string/1)}
    render_change(form(view, editor, targets))
    key = "#{a}-#{trainer.id}"
    assert has_element?(view, "input[name='staff[#{key}][price]'][value='1500,00']")
    render_submit(form(view, editor, %{"staff" => %{key => %{"price" => "1300"}}}))

    assert [%{price_minor: 130_000}] =
             Offers.for_service(s.branch, service.id, trainer.id, :system)

    assert [] == Offers.for_service(s.branch, service.id, trainer.id, :public)

    trainer = Repo.reload!(trainer)

    assert {:ok, preview} =
             Assignments.preview(
               owner,
               org,
               :performer,
               trainer.id,
               [b.id],
               Repo.revision(trainer)
             )

    assert Enum.any?(preview.rows, &(&1.type == :visit and &1.id == visit))

    assert {:ok, _} =
             Assignments.replace(
               owner,
               org,
               :performer,
               trainer.id,
               [b.id],
               Repo.revision(trainer),
               preview.token
             )

    assert {:ok, []} = Catalog.branch_performers(owner, org, a)
    assert {:ok, [%{id: historic_performer}]} = Journal.performers(owner, org, a, :history)
    assert historic_performer == trainer.id
    assert [] == Offers.for_service(s.branch, service.id, trainer.id, :system)
    assert [_] = Offers.for_service(b, service.id, trainer.id, :system)

    assert {:ok, events} = Ritmica.Audit.list_for_organization(owner, org)
    assert Enum.any?(events, &(&1.action == "performer.branch_withdrawn" and &1.branch_id == a))
  end

  test "stale or revoked editors and foreign assignments cannot write" do
    s = studio("workspace-editor-freshness")
    org = s.org.id
    branch = s.branch.id
    owner = s.owner.id
    trainer = performer(s)
    other = business(s.operator, "workspace-foreign")
    second = add_branch(s)
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:online_booking])

    conn = staff_conn(s.owner, "workspace-fresh-owner@example.test")
    path = NetworkWorkspace.path(org, :services, branch)
    {:ok, first, _} = live(conn, path)
    {:ok, stale, _} = live(conn, path)
    for view <- [first, stale], do: render_click(element(view, "#edit-service-#{s.service.id}"))
    service_form = "#editor-service-#{s.service.id}"
    render_submit(form(first, service_form, %{"name" => "Новая версия"}))

    assert render_submit(form(stale, service_form, %{"name" => "Устаревшая версия"})) =~
             "Данные изменились"

    assert Repo.reload!(s.service).name == "Новая версия"

    service = Repo.reload!(s.service)

    assert {:error, :not_found} =
             Assignments.replace(
               owner,
               org,
               :service,
               service.id,
               [branch, second.id, other.branch.id],
               Repo.revision(service),
               nil
             )

    refute Assignments.assigned?(org, :service, service.id, second.id)
    assert Assignments.assigned?(org, :service, service.id, branch)

    render_change(form(first, "#studio-service-filters", %{"location" => to_string(second.id)}))
    refute has_element?(first, "#edit-service-#{s.service.id}")

    render_change(form(first, "#studio-service-filters", %{"location" => to_string(branch)}))
    assert has_element?(first, "#edit-service-#{s.service.id}")

    render_change(form(first, "#studio-service-filters", %{"location" => ""}))
    assert has_element?(first, "#edit-service-#{s.service.id}")

    {:ok, local_service} =
      Catalog.save_branch_item(
        owner,
        org,
        branch,
        Catalog.Service,
        nil,
        %{name: "Local offering", duration_minutes: 45},
        :new
      )

    local = offer(%{s | service: local_service}, trainer, s.branch)
    assert {:ok, local_view, _} = live(conn, StudioNavigation.path(org, "services", branch))
    selector = "#editor-offering-#{local.id}"
    assert has_element?(local_view, selector <> " [name=online_editor]")
    assert {:ok, _} = Organizations.set_blocks(s.operator.id, org, [])
    refute has_element?(local_view, selector <> " [name=online_editor]")

    assert render_submit(element(local_view, selector), %{
             "price" => "4000",
             "online_editor" => "true",
             "revision" => Repo.revision(local)
           }) =~ "Модуль отключён"

    assert Repo.reload!(local) == local

    second_owner = account("Second owner")
    grant(s.owner, s.org, second_owner, :owner)
    second_conn = staff_conn(second_owner, "workspace-revoked-owner@example.test")
    assert {:ok, revoked, _} = live(second_conn, path)
    assert {:ok, _} = Identity.revoke_member(owner, org, second_owner.id)
    assert_redirect(revoked, "/panel/sign-in")

    assert {:error, :forbidden} =
             Catalog.update_service(
               second_owner.id,
               org,
               service.id,
               %{name: "Denied"},
               Repo.revision(service)
             )

    assert {:error, :forbidden} =
             Assignments.preview(
               second_owner.id,
               org,
               :performer,
               trainer.id,
               [branch],
               Repo.revision(trainer)
             )

    admin = account("Branch administrator")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    admin_conn = staff_conn(admin, "workspace-fresh-admin@example.test")
    assert {:ok, denied, html} = live(admin_conn, path)
    assert html =~ "Нет доступа"
    refute has_element?(denied, service_form)
  end
end
