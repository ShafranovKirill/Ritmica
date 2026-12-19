defmodule Ritmica.OrganizationPermissionsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.TestFixtures
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  @endpoint RitmicaWeb.Endpoint
  alias Ritmica.{Access, Catalog, Identity, NetworkRecords, Organizations, Permissions, Reports}

  setup do
    op = operator()
    s = business(op)
    b = add_branch(s)
    c = add_branch(s, "Third")
    user = account()
    member = grant(s.owner, s.org, user, :admin, [s.branch])
    {:ok, _} = Organizations.set_blocks(op.id, s.org.id, [:reports_and_payroll])

    %{
      op: op.id,
      org: s.org.id,
      owner: s.owner.id,
      actor: user.id,
      member: member.id,
      a: s.branch.id,
      b: b.id,
      c: c.id
    }
  end

  defp set(s, policy) do
    assert {:ok, :admin} = Identity.update_role(s.op, s.org, :admin, policy, :any)
  end

  test "organization history does not require contact visibility or grant local access", s do
    {:ok, client} =
      Ritmica.Customers.create(s.owner, s.org, s.b, %{
        name: "Other branch",
        phone: "+79991112233",
        contact_email: "private@example.test"
      })

    set(s, %{"network_customers" => true, "view_contacts" => false, "exchange" => true})
    assert {:ok, %{rows: [%{phone: nil}]}} = NetworkRecords.list(s.actor, s.org, :customers, %{})

    assert {:ok, %{total: 0}} =
             NetworkRecords.list(s.actor, s.org, :customer_history, %{
               "customer" => to_string(client.id)
             })

    assert {:error, :forbidden} =
             NetworkRecords.list(s.actor, s.org, :customers, %{"customer_phone" => client.phone})

    assert {:error, :forbidden} = NetworkRecords.export(s.actor, s.org, :customers, %{})
    assert {:error, :not_found} = Ritmica.Customers.get(s.actor, s.org, client.id)
  end

  test "explicit assignments never grant organization actions and revocation keeps other branches",
       s do
    for ids <- [[s.a, s.b], [s.a, s.b, s.c], [s.b]] do
      assert {:ok, _} = Identity.update_member_access(s.owner, s.org, s.member, ids, %{})
      assert {:ok, branches} = Organizations.list_branches(s.actor, s.org)
      assert Enum.sort(Enum.map(branches, & &1.id)) == Enum.sort(ids)

      for action <- Permissions.organization_actions() do
        assert {:error, :forbidden} = Access.authorize(s.actor, s.org, action)
      end
    end

    assert {:error, :forbidden} =
             Identity.update_member_access(s.actor, s.org, s.member, [s.a], %{})

    assert {:error, :forbidden} =
             Identity.update_role(s.actor, s.org, :admin, %{"edit_organization" => true}, :any)
  end

  test "each operation rechecks the active organization policy", s do
    other = business(operator(), "other-org")

    {:ok, _} =
      Organizations.set_blocks(other.org.created_by_id, other.org.id, [:reports_and_payroll])

    day = ~D[2026-12-15]

    operations = [
      network_reports: fn org -> Reports.network(s.actor, org, day, day) end,
      network_records: fn org -> NetworkRecords.list(s.actor, org, :records, %{}) end,
      network_customers: fn org -> NetworkRecords.list(s.actor, org, :customers, %{}) end,
      shared_entities: fn org -> Catalog.create_category(s.actor, org, %{name: "Shared"}) end,
      manage_branches: fn org ->
        Organizations.update_branch(s.actor, org, s.c, %{name: "Updated"})
      end,
      edit_organization: fn org -> Organizations.update_name(s.actor, org, %{name: "Updated"}) end
    ]

    for {key, operation} <- operations do
      set(s, %{to_string(key) => true, "edit_branch" => key == :shared_entities})

      for action <- Permissions.organization_actions() do
        assert {:ok, _} = Access.authorize(s.owner, s.org, action)
        assert match?({:ok, _}, Access.authorize(s.actor, s.org, action)) == (action == key)
      end

      assert {:ok, _} = operation.(s.org)
      assert {:error, :forbidden} = operation.(other.org.id)
      assert {:ok, [%{id: id}]} = Organizations.list_branches(s.actor, s.org)
      assert id == s.a
      set(s, %{})
      assert {:error, :forbidden} = operation.(s.org)
    end
  end

  test "analytics covers every branch without granting working access", s do
    set(s, %{"network_reports" => true})
    assert {:ok, %{branches: branches}} = Reports.today(s.actor, s.org)
    assert length(branches) == 3

    for id <- [s.b, s.c] do
      assert {:error, :not_found} = Organizations.get_branch(s.actor, s.org, id)
    end

    assert {:error, :forbidden} = NetworkRecords.list(s.actor, s.org, :customers, %{})
    {:ok, _} = Organizations.set_blocks(s.op, s.org, [])
    assert {:error, :block_disabled} = Reports.today(s.actor, s.org)
  end

  test "subject access, export, scope and module gates remain independent", s do
    set(s, %{"network_customers" => true, "network_records" => true, "exchange" => false})

    for kind <- [:customers, :records] do
      assert {:ok, _} = NetworkRecords.list(s.actor, s.org, kind, %{"location" => to_string(s.c)})
      assert {:error, :forbidden} = NetworkRecords.export(s.actor, s.org, kind, %{})
    end

    set(s, %{
      "shared_entities" => true,
      "edit_branch" => true,
      "catalog" => false,
      "finance" => false,
      "crm" => false,
      "network_reports" => true,
      "reports" => false,
      "network_customers" => true,
      "customers" => false,
      "network_records" => true,
      "journal" => false
    })

    for action <- [
          :network_reports,
          :network_customers,
          :network_records,
          :network_catalog,
          :shared_benefits,
          :shared_promotions
        ] do
      assert {:error, :forbidden} = Access.authorize(s.actor, s.org, action)
    end

    set(s, %{"shared_entities" => true, "edit_branch" => true})
    assert {:error, :block_disabled} = Ritmica.Promotions.list(s.actor, s.org, nil)

    set(
      s,
      Map.put(
        Map.new(Permissions.organization_actions(), &{to_string(&1), true}),
        "data_scope",
        "own"
      )
    )

    for action <- Permissions.organization_actions(),
        do: assert({:error, :forbidden} = Access.authorize(s.actor, s.org, action))
  end

  test "legacy catalog access is reported separately and never expands to loyalty", s do
    set(s, %{"network_catalog" => true, "edit_branch" => true})

    {:ok, _} =
      Identity.update_member_access(s.owner, s.org, s.member, [], %{"all_branches" => true})

    assert {:ok, report} = Identity.organization_permission_report(s.op, s.org)

    assert %{
             before: [:network_catalog],
             current: [:network_catalog],
             review_catalog: true,
             lost: [],
             gained: []
           } = Enum.find(report, &(&1.role == :admin))

    assert {:error, :forbidden} = Identity.organization_permission_report(s.actor, s.org)

    for action <- [:shared_benefits, :shared_promotions],
        do: assert({:error, :forbidden} = Access.authorize(s.actor, s.org, action))
  end

  test "quick panel excludes the booking shortcut without booking permission", s do
    Ritmica.WorkplaceFixtures.capture_workplace_mail()
    set(s, %{"journal" => true, "book" => false})
    conn = Ritmica.WorkplaceFixtures.staff_conn(%{id: s.actor}, "read-only-journal@example.test")
    journal = RitmicaWeb.JournalPaths.journal_path(s.org, s.a, %{})

    {:ok, view, _} = live(conn, journal)
    refute has_element?(view, "#journal-new-booking")
    render_click(element(view, "#work-account-menu button[phx-value-enabled=true]"))

    assert has_element?(view, "#work-nav-journal a[href='#{journal}'][aria-current=page]")
    refute has_element?(view, ".branch-panel-grid a[aria-label='Записать на услугу']")
  end

  test "delegated screens recheck grants and restrict journal links", s do
    Ritmica.WorkplaceFixtures.capture_workplace_mail()
    conn = Ritmica.WorkplaceFixtures.staff_conn(%{id: s.actor}, "delegated@example.test")
    path = "/panel/companies/#{s.org}/network/"
    set(s, %{"network_reports" => true})
    overview = path <> "overview?branch=#{s.a}"

    journal = RitmicaWeb.JournalPaths.journal_path(s.org, s.a, %{})

    assert {:error, {:live_redirect, %{to: ^journal}}} =
             live(conn, RitmicaWeb.StudioNavigation.network_path(s.org, s.a))

    {:ok, view, _} = live(conn, overview)
    assert has_element?(view, "#report-network", "Third")

    assert has_element?(
             view,
             ~s|#work-sidebar-nav [aria-label="Компания"] a:only-child|,
             "Сводная аналитика"
           )

    render_click(with_target(view, "#workplace-sidebar"), "panel-favorite", %{
      "key" => "network_report",
      "selected" => "true"
    })

    render_click(element(view, "#work-account-menu button[phx-value-enabled=true]"))
    assert has_element?(view, ".branch-quick-panel a[href='#{path}overview?branch=#{s.a}']")
    render_click(element(view, "#work-account-menu button[phx-value-enabled=false]"))
    refute has_element?(view, "#work-branch-menu [data-workspace-option='#{s.c}']")
    render_submit(view, "today-filter", %{"location" => to_string(s.c)})

    assert_patch(
      view,
      RitmicaWeb.NetworkWorkspace.path(s.org, :overview, s.a, %{"location" => s.c})
    )

    assert has_element?(view, "#report-network tbody tr:only-child", "Third")

    assert has_element?(
             view,
             "#work-sidebar-nav a[href='/panel/companies/#{s.org}/locations/#{s.a}/journal']"
           )

    refute has_element?(view, "#report-network a[href*='/locations/#{s.c}/journal']")

    assert {:error, :forbidden} =
             Reports.Analytics.read(
               s.actor,
               s.org,
               {:network, :all},
               ~D[2026-12-01],
               ~D[2026-12-02],
               %{detail: :audience}
             )

    {:ok, analytics, _} = live(conn, path <> "analytics/network?branch=#{s.a}")
    refute has_element?(analytics, "main a[href*='/locations/#{s.c}/journal']")
    set(s, %{"network_customers" => true, "view_contacts" => false})
    send(view.pid, :workplace_access_changed)
    refute has_element?(view, "#report-network")
    {:ok, customers, _} = live(conn, path <> "customers?branch=#{s.a}")
    assert has_element?(customers, "#network-register-results")

    assert has_element?(
             customers,
             ~s|#work-sidebar-nav [aria-label="Компания"] a:only-child|,
             "Клиенты"
           )

    refute has_element?(customers, "[name=customer_phone]")
    render_click(element(customers, "#work-account-menu button[phx-value-enabled=true]"))
    refute has_element?(customers, ".branch-quick-panel a[href*='/network/overview']")
    render_click(element(customers, "#work-account-menu button[phx-value-enabled=false]"))
    set(s, %{"manage_branches" => true})
    {:ok, branches, _} = live(conn, path <> "locations?branch=#{s.a}&edit_branch=#{s.c}")
    assert has_element?(branches, "#editor-branch-#{s.c}")
    refute has_element?(branches, ~s|#work-sidebar-nav [aria-label="Компания"]|)
    assert has_element?(branches, "#sidebar-add-branch")
    set(s, %{"edit_organization" => true})
    {:ok, profile, _} = live(conn, path <> "settings/profile?branch=#{s.a}")
    assert has_element?(profile, "#editor-organization-new")
    set(s, %{})
    send(profile.pid, :workplace_access_changed)
    refute has_element?(profile, "#editor-organization-new")
    assert {:error, :forbidden} = Organizations.update_name(s.actor, s.org, %{name: "Blocked"})
  end
end
