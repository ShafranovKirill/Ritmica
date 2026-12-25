defmodule Ritmica.Browser.OwnerSetupTest do
  use Ritmica.DataCase, async: false

  import Phoenix.ConnTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0]

  alias Ritmica.{Catalog, Identity, Organizations, Workplace}
  alias Ritmica.Organizations.OwnerSetup
  alias RitmicaWeb.StudioNavigation

  @endpoint RitmicaWeb.Endpoint
  @moduletag :browser
  @moduletag timeout: 180_000

  test "first entry and returning to owner setup in Chrome" do
    :ok = capture_workplace_mail()

    pending_master = provision("master", "pending-master", "Мастерская движения")
    pending_pro = provision("pro", "pending-pro", "Студия движения")
    new_pro = finish(provision("pro", "new-pro", "Студия дыхания"))
    master = finish(provision("master", "master", "Кабинет Екатерины"))
    pro = finish(provision("pro", "pro", "Студия баланса"))

    {:ok, branch} =
      Organizations.create_branch(pro.actor, pro.org, %{
        name: "Центр",
        address: "Садовая 1",
        time_zone: "Europe/Moscow"
      })

    {:ok, other_branch} =
      Organizations.create_branch(pro.actor, pro.org, %{
        name: "Южная студия движения и восстановления на набережной",
        address: "Набережная 12",
        time_zone: "Europe/Moscow"
      })

    {:ok, performer} = Catalog.create_performer(pro.actor, pro.org, %{name: "Анна Орлова"})
    {:ok, _} = Catalog.assign_performer(pro.actor, pro.org, branch.id, performer.id)

    {:ok, category} =
      Catalog.create_category(pro.actor, pro.org, %{name: "Здоровье", format: "individual"})

    {:ok, service} =
      Catalog.create_service(pro.actor, pro.org, %{
        name: "Занятие на реформере",
        category_id: category.id,
        duration_minutes: 50
      })

    {:ok, _} =
      Catalog.put_offering(pro.actor, pro.org, branch.id, performer.id, service.id, %{
        price_minor: 150_000,
        public: false
      })

    {:ok, member} =
      Identity.create_staff(
        pro.actor,
        pro.org,
        "cabinet-staff@example.test",
        "Елена Соколова",
        :performer,
        [branch.id],
        "Browser-test-1234",
        []
      )

    {:ok, [master_branch]} = Organizations.list_branches(master.actor, master.org)

    scenarios = %{
      "sign-in" => %{path: "/panel/sign-in"},
      "invitation" => %{path: "/panel/register"},
      "pending-master" => authenticated(pending_master, company(pending_master)),
      "pending-pro" => authenticated(pending_pro, company(pending_pro)),
      "new-pro" => authenticated(new_pro, "/panel"),
      "master" =>
        authenticated(master, "/panel",
          after_path: "#{company(master)}?setup=1&location=#{master_branch.id}"
        ),
      "pro" =>
        authenticated(pro, "/panel",
          after_path: "#{company(pro)}?setup=1&location=#{branch.id}",
          other_branch: other_branch.id
        ),
      "unassigned" =>
        authenticated(
          %{actor: member.account_id, email: "cabinet-staff@example.test"},
          company(pro)
        ),
      "settings" => authenticated(pro, StudioNavigation.path(pro.org, :settings_index, branch.id))
    }

    {output, status} =
      System.cmd("node", ["test/browser/owner_setup.mjs"],
        stderr_to_stdout: true,
        env: [{"OWNER_SETUP_BROWSER_SCENARIOS", Jason.encode!(scenarios)}]
      )

    assert status == 0, output
    if System.get_env("RITMICA_SETUP_CAPTURE_DIR"), do: IO.write(output)
  end

  defp provision(mode, key, name) do
    operator = Ritmica.TestFixtures.operator()
    email = "cabinet-#{key}@example.test"

    {:ok, org} =
      OwnerSetup.provision(
        operator.id,
        "cabinet-#{key}",
        %{"mode" => mode, "email" => email, "name" => name},
        "Browser-test-1234"
      )

    %{org: org, actor: Repo.get!(OwnerSetup, org).setup_owner_id, email: email, name: name}
  end

  defp finish(owner) do
    {:ok, _} =
      OwnerSetup.finish(owner.actor, owner.org, 2, %{
        "name" => owner.name,
        "owner_kind" => "individual"
      })

    owner
  end

  defp authenticated(owner, path, context \\ []) do
    {:ok, token} = Workplace.password_login(owner.email, "Browser-test-1234", "staff")
    conn = Plug.Test.init_test_session(build_conn(), %{"workplace_staff" => token})
    cookie = get(conn, "/panel/sign-in").resp_cookies["_ritmica_work"].value
    Map.merge(%{path: path, cookie: cookie}, Map.new(context))
  end

  defp company(owner), do: "/panel/companies/#{owner.org}"
end
