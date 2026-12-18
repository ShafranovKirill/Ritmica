defmodule Ritmica.YooKassaTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.AdminPaymentFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.Payments.{Attempt, CashEntry, Receipt, Refund, Route, Share, Worker}
  alias RitmicaWeb.FinanceNavigation

  @endpoint RitmicaWeb.Endpoint

  defmodule Transport do
    def post_json("https://api.yookassa.ru/v3/payments" = url, payload, headers) do
      send(self(), {:request, url, payload, headers})
      {"idempotence-key", key} = List.keyfind!(headers, "idempotence-key", 0)
      operations = Process.get({__MODULE__, :operations}, %{})

      case Map.fetch(operations, key) do
        {:ok, response} ->
          {:ok, response}

        :error ->
          response =
            Map.merge(payload, %{
              "id" => "yookassa-stored-payment",
              "status" => "succeeded",
              "test" => true,
              "recipient" => %{"account_id" => "441"}
            })

          Process.put({__MODULE__, :operations}, Map.put(operations, key, response))
          {:error, :timeout}
      end
    end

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

  test "a retry after a lost payment response preserves the provider key, amount and allocation" do
    {s, store, trainer} = payment_studio("yookassa")
    {attempt, booking} = pending_payment(s, store, trainer, "lost-payment-response", ~T[10:00:00])
    org = s.org.id
    attempt_id = attempt.id
    prefix = Ritmica.OrganizationStorage.studio_prefix(org)

    assert [job] = all_enqueued(worker: Worker, args: %{kind: "payment", organization_id: org})

    # The provider has accepted the request, but the client only receives a transport error.
    assert {:snooze, 30} = Worker.perform(%{job | attempt: 1})
    assert_received {:request, "https://api.yookassa.ru/v3/payments", payload, headers}
    assert payload["amount"] == %{"currency" => "RUB", "value" => "1500.00"}
    assert {"idempotence-key", attempt.reference} in headers

    assert %{status: :pending, external_id: nil, dispatched_at: %DateTime{}} =
             Repo.reload!(attempt)

    assert :ok = Worker.perform(%{job | attempt: 2})
    assert_received {:request, "https://api.yookassa.ru/v3/payments", ^payload, ^headers}

    assert :ok = Worker.perform(%{job | attempt: 3})
    refute_received {:request, _, _, _}

    assert [{key, %{"id" => "yookassa-stored-payment"}}] =
             Map.to_list(Process.get({Transport, :operations}))

    assert key == attempt.reference

    assert [%Attempt{id: ^attempt_id, status: :succeeded, external_id: "yookassa-stored-payment"}] =
             Repo.all(Attempt, prefix: prefix)

    assert %Route{organization_id: ^org, attempt_id: ^attempt_id} =
             Repo.get!(Route, attempt.reference)

    assert [%Share{attempt_id: ^attempt_id, booking_id: ^booking}] =
             Repo.all(Share, prefix: prefix)

    assert [%CashEntry{attempt_id: ^attempt_id}] = Repo.all(CashEntry, prefix: prefix)
    assert [%Receipt{attempt_id: ^attempt_id}] = Repo.all(Receipt, prefix: prefix)
  end

  test "a refund from the finance screen retries with the same provider key and exact amount" do
    {s, store, trainer} = payment_studio("yookassa")
    {pending, booking} = pending_payment(s, store, trainer, "yookassa-payment", ~T[10:00:00])
    payment = complete_payment(pending, store)
    conn = staff_conn(s.owner, "yookassa-finance@example.test")
    path = FinanceNavigation.path(s.org.id, :payments, s.branch.id, %{"detail" => payment.id})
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
