defmodule Ritmica.Browser.WorkplaceTest do
  use Ritmica.DataCase, async: false
  alias RitmicaWeb.{FinanceNavigation, GrowthNavigation}

  import Phoenix.ConnTest
  @endpoint RitmicaWeb.Endpoint
  @moduletag :browser
  @moduletag timeout: 90_000

  test "owner opens CRM and loyalty drawers in Chrome" do
    s = Ritmica.SchedulingFixtures.provisioned_studio("browser")
    o = s.org.id
    b = s.branch.id
    email = "browser@example.test"
    password = Ritmica.Workplace.random_token()
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, o, [:crm, :passes_and_gift_cards])
    {:ok, _} = Ritmica.Workplace.provision_staff_password(s.owner.id, o, email, password)

    :ok = Ritmica.WorkplaceFixtures.capture_workplace_mail()

    operator =
      Ritmica.WorkplaceFixtures.work_conn(s.operator, "browser-op@example.test", "operator")

    cookie = get(operator, "/admin").resp_cookies["_ritmica_work"].value

    {output, status} =
      System.cmd("node", ["test/browser/workplace.mjs"],
        stderr_to_stdout: true,
        env: [
          {"LOCATION", "/panel/companies/#{o}/locations/#{b}"},
          {"OPERATOR_COOKIE", cookie},
          {"TEST_EMAIL", email},
          {"TEST_PASSWORD", password},
          {"SEGMENTS", GrowthNavigation.path(o, :segments, b)},
          {"CUSTOMER", s.customer.name},
          {"PASSES", FinanceNavigation.path(o, :types, b, %{"kind" => "pass"})},
          {"CERTIFICATES", FinanceNavigation.path(o, :types, b, %{"kind" => "certificate"})}
        ]
      )

    assert status == 0, output
  end
end
