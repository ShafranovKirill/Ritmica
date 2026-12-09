defmodule Ritmica.YooKassaTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.AdminPaymentFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.Payments.{Refund, Worker}
  alias RitmicaWeb.FinanceLive

  @endpoint RitmicaWeb.Endpoint

  defmodule Transport do
    def post_json(url, payload, headers) do
      send(self(), {:request, url, payload, headers})
      Process.get({__MODULE__, :response}, {:error, :provider_unavailable})
    end
  end

  setup do
    capture_workplace_mail()
    previous = Application.get_env(:ritmica, :yookassa_http)
    Application.put_env(:ritmica, :yookassa_http, Transport)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :yookassa_http, previous),
        else: Application.delete_env(:ritmica, :yookassa_http)
    end)
  end

  test "a refund from the finance screen retries with the same provider key and exact amount" do
    {s, store, trainer} = payment_studio("yookassa")
    {pending, booking} = pending_payment(s, store, trainer, "yookassa-payment", ~T[10:00:00])
    payment = complete_payment(pending, store)
    conn = staff_conn(s.owner, "yookassa-finance@example.test")
    path = FinanceLive.path(s.org.id, :payments, s.branch.id, %{"detail" => payment.id})
    {:ok, view, _} = live(conn, path)

    view
    |> form("#finance-refund-#{booking}", values: %{amount: "125,05", reason: "Тестовый возврат"})
    |> render_submit()

    assert has_element?(view, "ritmica-toast", "Операция сохранена.")

    assert [job] =
             all_enqueued(worker: Worker, args: %{kind: "refund", organization_id: s.org.id})

    prefix = Ritmica.OrganizationStorage.studio_prefix(s.org.id)
    refund = Repo.get!(Refund, job.args["id"], prefix: prefix)

    assert {:snooze, 30} = Worker.perform(job)
    assert_received {:request, "https://api.yookassa.ru/v3/refunds", payload, headers}
    assert payload["amount"] == %{"currency" => "RUB", "value" => "125.05"}
    assert payload["payment_id"] == payment.external_id
    assert {"idempotence-key", refund.reference} in headers
    assert Repo.reload!(refund).status == :pending

    Process.put(
      {Transport, :response},
      {:ok, Map.merge(payload, %{"id" => "yookassa-test-refund", "status" => "succeeded"})}
    )

    assert :ok = Worker.perform(%{job | attempt: 2})
    assert_received {:request, "https://api.yookassa.ru/v3/refunds", ^payload, ^headers}
    assert Repo.reload!(refund).status == :succeeded
  end
end
