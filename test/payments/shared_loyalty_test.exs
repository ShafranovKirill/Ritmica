defmodule Ritmica.SharedLoyaltyTest do
  use Ritmica.DataCase, async: false
  import Ritmica.TestFixtures
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]
  alias Ritmica.{BenefitTypes, Identity, LoyaltyScope, Organizations, Promotions, Repo}
  alias Ritmica.BenefitTypes.Type
  alias RitmicaWeb.{StudioNavigation, FinanceNavigation}
  @endpoint RitmicaWeb.Endpoint

  setup do
    capture_workplace_mail()
    s = provisioned_business("shared-loyalty")
    b = add_branch(s)
    admin = account("Desk")
    grant(s.owner, s.org, admin, :admin, [b])
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm, :passes_and_gift_cards])

    {:ok, _} =
      Identity.update_role(
        s.operator.id,
        o,
        :admin,
        %{"edit_branch" => true, "finance" => true, "crm" => true, "network_catalog" => true},
        :any
      )

    %{
      s: s,
      o: o,
      a: s.branch.id,
      b: b.id,
      u: s.owner.id,
      desk: admin.id,
      desk_user: admin,
      conn: staff_conn(s.owner, "shared-loyalty@example.test")
    }
  end

  test "promotion scope, local exclusion and price", %{
    s: s,
    o: o,
    a: a,
    b: b,
    u: u,
    desk: desk,
    conn: conn
  } do
    path = StudioNavigation.path(o, "promotions", a)

    assert {:error, {:live_redirect, %{to: ^path}}} =
             live(conn, RitmicaWeb.NetworkWorkspace.path(o, "loyalty/promotions", a))

    {:ok, v, _} = live(conn, path)
    v |> element("#add_promotion-trigger") |> render_click()
    v |> form("#promotion-form", %{name: "Holiday", percent: 10}) |> render_submit()
    {:ok, [local]} = Promotions.list(u, o, a)
    assert local.owner_branch_id == a
    {:ok, []} = Promotions.list(u, o, b)
    refute has_element?(v, "#promotions [role=switch]")
    render_click(element(v, "#edit-promotion-#{local.id}"))
    render_submit(form(v, "#promotion-form", active: false))
    assert {:ok, [%{active: false}]} = Promotions.list(u, o, a)
    render_click(element(v, "#edit-promotion-#{local.id}"))
    render_submit(form(v, "#promotion-form", active: true))
    assert {:ok, [%{active: true}]} = Promotions.list(u, o, a)
    v |> element("#edit-promotion-#{local.id}") |> render_click()
    v |> form("#promotion-form", %{shared: true}) |> render_submit()
    assert has_element?(v, "#promotion-form [role=status]")
    v |> form("#promotion-form") |> render_submit()
    assert has_element?(v, "#promotions .work-badge", "Общая")
    {:ok, [p]} = Promotions.list(desk, o, b)

    save = fn user, branch, item, attrs ->
      Promotions.save(user, o, branch, item, Map.put(attrs, "revision", Repo.revision(item)), [])
    end

    assert {:error, :forbidden} = save.(desk, b, p, %{"percent" => 40})
    assert {:ok, hidden} = LoyaltyScope.visibility(desk, o, b, Promotions, p.id, false)
    {:ok, updated} = save.(u, a, hidden, %{"percent" => 20})
    c = add_branch(s, "Third").id

    for {branch, price} <- [{a, 800}, {b, 1000}, {c, 800}] do
      assert {:ok, {^price, _}} =
               Ritmica.Access.run(u, o, :crm, fn _ ->
                 {:ok, Ritmica.CRM.price(o, 1, 1, 1000, nil, "RUB", branch)}
               end)
    end

    {:ok, shown} = LoyaltyScope.visibility(desk, o, b, Promotions, updated.id, true)
    assert {:error, {:scope_review, r}} = save.(u, a, shown, %{"shared" => "false"})

    assert {:ok, %{owner_branch_id: ^a}} =
             save.(u, a, shown, %{"shared" => "false", "confirmation" => r.token})

    assert {:ok, []} = Promotions.list(u, o, b)
  end

  for kind <- ["pass", "certificate"] do
    test "#{kind} scope and exclusions", %{
      s: s,
      o: o,
      a: a,
      b: b,
      u: u,
      desk: desk,
      desk_user: desk_user,
      conn: conn
    } do
      kind = unquote(kind)
      path = FinanceNavigation.path(o, :types, a, %{"kind" => kind})
      {:ok, v, _} = live(conn, path)
      v |> element("#finance-open-type") |> render_click()

      assert has_element?(
               v,
               ~s(#finance-type-form input[name="values[service]"][value=""][checked])
             )

      fields = if kind == "pass", do: %{visits: "4"}, else: %{nominal: "2000"}

      v
      |> form("#finance-type-form", values: Map.put(fields, :name, "Product"))
      |> render_submit()

      {:ok, [local]} = BenefitTypes.list(u, o, a)
      assert local.owner_branch_id == a
      assert {:ok, []} = BenefitTypes.list(u, o, b)
      refute has_element?(v, ".admin-page-heading", "К программе лояльности")
      refute has_element?(v, "#benefit-types [role=switch]")
      toggle = "#finance-type-form input[role=switch][name='values[branch_enabled]']"
      assert {:error, _} = LoyaltyScope.visibility(u, o, b, Type, local.id, false)

      {:ok, customer} =
        Ritmica.Customers.create(u, o, a, %{name: "Client", phone: "+79991234567"})

      issue = fn ->
        BenefitTypes.issue(u, o, a, Ecto.UUID.generate(), local.id, customer.id, nil)
      end

      assert {:ok, issued} = issue.()
      render_click(element(v, "#finance-edit-type-#{local.id}"))
      assert has_element?(v, toggle <> "[checked]")
      render_change(form(v, "#finance-type-form", values: %{branch_enabled: false}))
      assert {:ok, [_]} = BenefitTypes.list(u, o, a)
      render_submit(form(v, "#finance-type-form", values: %{branch_enabled: false}))
      assert has_element?(v, "#benefit-types", "Выключен")
      assert {:ok, []} = BenefitTypes.list(u, o, a)
      assert {:error, :not_found} = issue.()
      assert Repo.reload!(issued) == issued
      render_click(element(v, "#finance-edit-type-#{local.id}"))
      refute has_element?(v, toggle <> "[checked]")
      render_submit(form(v, "#finance-type-form", values: %{branch_enabled: true}))
      assert {:ok, [%{branch_visible: true}]} = BenefitTypes.list(u, o, a)

      for order <- ~w(reverse lowest highest) do
        render_change(element(v, "#finance-type-filters"), %{"name" => "prod", "sort" => order})
        assert has_element?(v, "#benefit-types", "Product")
      end

      render_change(element(v, "#finance-type-filters"), %{"name" => "absent", "sort" => ""})
      refute has_element?(v, "#benefit-types")
      render_change(element(v, "#finance-type-filters"), %{"name" => "", "sort" => ""})
      v |> element("#finance-edit-type-#{local.id}") |> render_click()
      v |> form("#finance-type-form", values: %{shared: true}) |> render_submit()
      assert has_element?(v, "#finance-type-form [role=status]")
      v |> form("#finance-type-form") |> render_submit()
      assert has_element?(v, "tbody .work-badge", "Общий")
      {:ok, [t]} = BenefitTypes.list(desk, o, b)

      desk_conn = staff_conn(desk_user, "local-manager@example.test")

      {:ok, local_view, _} =
        live(desk_conn, FinanceNavigation.path(o, :types, b, %{"kind" => kind}))

      render_click(element(local_view, "#finance-edit-type-#{t.id}"))
      refute has_element?(local_view, "#finance-type-form")
      render_submit(form(local_view, "#finance-availability", visible: false))
      assert {:ok, []} = BenefitTypes.list(desk, o, b)
      assert {:ok, [_]} = BenefitTypes.list(u, o, a)
      render_click(element(local_view, "#finance-edit-type-#{t.id}"))
      render_submit(form(local_view, "#finance-availability", visible: true))
      {:ok, [t]} = BenefitTypes.list(desk, o, b)

      terms =
        if kind == "pass",
          do: %{visits: 5},
          else: %{expires_on: nil, partial: true, combine: true}

      save = fn user, branch, item, attrs ->
        BenefitTypes.save(
          user,
          o,
          branch,
          Ecto.UUID.generate(),
          Map.put(attrs, :name, "Updated"),
          terms,
          [],
          item.id,
          Repo.revision(item)
        )
      end

      assert {:error, :forbidden} = save.(desk, b, t, %{})
      {:ok, hidden} = LoyaltyScope.visibility(desk, o, b, Type, t.id, false)
      {:ok, [_]} = save.(u, a, hidden, %{shared: true})
      assert {:ok, []} = BenefitTypes.list(u, o, b)
      assert {:ok, [%{branch_visible: false}]} = BenefitTypes.list(u, o, b, :manage)
      c = add_branch(s, "Third").id
      assert {:ok, [%{name: "Updated"}]} = BenefitTypes.list(u, o, c)
      {:ok, shown} = LoyaltyScope.visibility(desk, o, b, Type, t.id, true)
      assert {:ok, [%{name: "Updated"}]} = BenefitTypes.list(desk, o, b)
      assert {:error, {:scope_review, r}} = save.(u, a, shown, %{shared: false})
      assert {:ok, [_]} = save.(u, a, shown, %{shared: false, confirmation: r.token})
      assert {:ok, []} = BenefitTypes.list(u, o, b)
    end
  end
end
