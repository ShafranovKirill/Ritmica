defmodule Ritmica.OperatorIntegrationsTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, work_conn: 3]
  alias Ritmica.PlatformIntegrations

  @endpoint RitmicaWeb.Endpoint

  defmodule Provider do
    def post_json(_, %{query: "Москва", count: 1}, [{"authorization", "Token valid-demo-token"}]),
      do: {:ok, %{"suggestions" => []}}

    def post_json(_, _, _), do: {:error, :rejected}
  end

  setup do
    capture_workplace_mail()
    previous = Application.fetch_env(:ritmica, :dadata_http)
    Application.put_env(:ritmica, :dadata_http, Provider)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:ritmica, :dadata_http, old)
        :error -> Application.delete_env(:ritmica, :dadata_http)
      end
    end)
  end

  test "provider drawer shows saved status, separates draft checks and never exposes the saved key" do
    actor = operator()
    conn = work_conn(actor, "integration-status@example.test", "operator")
    {:ok, view, _} = live(conn, "/operator/integrations")
    assert has_element?(view, "#provider-dadata", "Не настроено")
    assert has_element?(view, "#provider-regru", "Локальный режим")
    view |> element("#configure-dadata") |> render_click()

    assert has_element?(
             view,
             "#integration-drawer-dadata .detail-tabs a[aria-current=page]",
             "Состояние"
           )

    assert has_element?(view, "#integration-drawer-dadata", "Ещё не проводилась")
    view |> element("#integration-drawer-dadata .detail-tabs a", "Настройки") |> render_click()
    assert has_element?(view, "#integration-dadata")

    view |> form("#integration-dadata", %{"token" => "valid-demo-token"}) |> render_submit()
    assert has_element?(view, "#provider-dadata", "Не проверено")
    refute render(view) =~ "valid-demo-token"

    view |> element("#integration-drawer-dadata .detail-tabs a", "Состояние") |> render_click()
    assert has_element?(view, "ritmica-toast button[phx-click=undo-integration]")

    view
    |> element("#integration-drawer-dadata button[phx-click=check-integration]")
    |> render_click()

    assert has_element?(view, "#provider-dadata", "Работает")
    assert has_element?(view, "#integration-drawer-dadata", "Последняя проверка")
    refute has_element?(view, "#integration-drawer-dadata", "Ещё не проводилась")

    view |> element("#integration-drawer-dadata .detail-tabs a", "Настройки") |> render_click()

    view
    |> render_submit("integration", %{
      "provider" => "dadata",
      "intent" => "check",
      "token" => "bad-draft"
    })

    assert has_element?(view, "ritmica-toast", "DaData отклонила запрос")
    assert has_element?(view, "#provider-dadata", "Работает")
    refute render(view) =~ "valid-demo-token"
    assert {:ok, %{"token" => "valid-demo-token"}} = PlatformIntegrations.credentials("dadata")

    {:ok, reopened, _} = live(conn, "/operator/integrations?configure=dadata&tab=status")
    assert has_element?(reopened, "#provider-dadata", "Работает")
    assert has_element?(reopened, "#integration-drawer-dadata", "Подключение работает.")
  end
end
