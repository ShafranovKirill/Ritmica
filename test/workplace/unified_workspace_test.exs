defmodule Ritmica.UnifiedWorkspaceTest do
  use Ritmica.DataCase, async: false
  import Phoenix.LiveViewTest
  import Phoenix.ConnTest
  import Ritmica.TestFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]
  alias Ritmica.{BenefitTypes, Catalog, Identity, Organizations, Reports}
  alias Ritmica.Catalog.Service
  @endpoint RitmicaWeb.Endpoint

  test "a branch sale does not grant shared editing or access to the owner's report" do
    capture_workplace_mail()
    s = Ritmica.SchedulingFixtures.provisioned_studio("workspace-sale")
    owner = s.owner.id
    org = s.org.id
    a = s.branch.id
    desk = account("Desk")
    grant(s.owner, s.org, desk, :admin, [s.branch])
    b = add_branch(s).id
    c = add_branch(s, "Third").id

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, org, [
        :reports_and_payroll,
        :payments,
        :passes_and_gift_cards
      ])

    policy = %{"catalog" => true, "finance" => true, "edit_branch" => true, "reports" => true}

    set = fn attrs ->
      Identity.update_role(s.operator.id, org, :admin, Map.merge(policy, attrs), :any)
    end

    {:ok, _} = set.(%{})
    assert {:ok, [%{id: ^a}]} = Organizations.list_branches(desk.id, org)

    attrs = %{
      name: "Common",
      duration_minutes: 45,
      price_min_minor: 6000,
      category_id: s.service.category_id,
      shared: true
    }

    assert {:error, :forbidden} =
             Catalog.save_branch_item(desk.id, org, a, Service, nil, attrs, :new)

    assert {:ok, item} = Catalog.save_branch_item(owner, org, a, Service, nil, attrs, :new)

    for branch <- [a, b, c] do
      assert {:ok, services} = Catalog.branch_service_definitions(owner, org, branch)
      assert Enum.any?(services, &(&1.id == item.id and &1.price_min_minor == 6000))
    end

    gift = %{kind: :certificate, name: "Card", nominal_minor: 200_000, currency: "RUB"}

    {:ok, [type]} =
      BenefitTypes.create(owner, org, "type", gift, %{
        expires_on: nil,
        partial: true,
        combine: true
      })

    for user <- [owner, desk.id] do
      assert {:ok, %{available_minor: 200_000}} =
               BenefitTypes.issue(user, org, a, "sale-#{user}", type, s.customer.id, :cash)
    end

    assert {:ok, %{branches: branches}} = Reports.today(owner, org)
    assert length(branches) == 3
    conn = staff_conn(desk, "desk-workspace@example.test")
    path = RitmicaWeb.NetworkWorkspace.path(org, :overview, a)
    {:ok, denied, _} = live(conn, path)
    refute has_element?(denied, "#report-network")
    assert {:error, :forbidden} = Reports.today(desk.id, org)
    {:ok, _} = set.(%{"network_reports" => true})
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#report-network", "Third")
    {:ok, _} = set.(%{})
    render_submit(view, "today-filter", %{"location" => to_string(c)})
    refute has_element?(view, "#report-network")
    assert {:error, :forbidden} = Reports.today(desk.id, org)
  end
end
