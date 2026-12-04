defmodule Ritmica.FinanceWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  @endpoint RitmicaWeb.Endpoint

  setup do: capture_workplace_mail()

  test "finance sheets apply benefits, accept the balance and review a receipt and idempotent refund" do
    alias Ritmica.{BenefitTypes, Bookings, Organizations, Payments, Registries, Repo}
    alias Ritmica.Payments.{CashEntry, Refund}
    alias RitmicaWeb.FinanceLive

    s = studio("stage-seven-finance")
    actor = s.owner.id
    org = s.org.id
    branch = s.branch.id
    trainer = performer(s)
    shift(s, trainer)

    assert {:ok, _} =
             Organizations.set_blocks(s.operator.id, org, [:payments, :passes_and_gift_cards])

    conn = staff_conn(s.owner, "finance-owner@example.test")
    types_path = FinanceLive.path(org, :types, branch, %{"new" => "pass"})
    assert {:ok, types, _} = live(conn, types_path)

    assert types
           |> form("#finance-type-form",
             values: %{
               kind: "pass",
               name: "Pilates x 3",
               visits: "3",
               currency: "RUB"
             }
           )
           |> render_submit() =~ "Pilates x 3"

    assert {:ok, [template]} = BenefitTypes.list(actor, org)
    issue_path = FinanceLive.path(org, :passes, branch, %{"new" => "issue"})
    assert {:ok, issue, _} = live(conn, issue_path)

    assert issue
           |> form("#finance-issue", values: %{customer: s.customer.id, type: template.id})
           |> render_submit() =~ "Операция сохранена"

    assert {:ok, [pass_visit]} =
             Bookings.book(actor, org, "visit-covered-by-pass", s.customer.id, [
               selection(s, moment(s, ~T[11:00:00]), trainer)
             ])

    assert {:ok, [card_visit]} =
             Bookings.book(actor, org, "visit-partially-covered", s.customer.id, [
               selection(s, moment(s, ~T[13:00:00]), trainer)
             ])

    assert {:ok, pass_ui, _} = live(conn, "/admin/organizations/#{org}/visits/#{pass_visit}")
    assert pass_ui |> form("#visit-finance-pass") |> render_submit() =~ "Зарезервировано"

    assert {:ok, %{rows: [%{available: 2}]}} =
             Registries.list(actor, org, :passes, %{branch_id: branch})

    assert {:ok, _} =
             Ritmica.Certificates.issue(actor, org, "card", s.customer.id, 50_000, "RUB", %{
               expires_on: nil,
               partial: true,
               combine: true
             })

    assert {:ok, card_ui, _} = live(conn, "/admin/organizations/#{org}/visits/#{card_visit}")

    assert card_ui
           |> form("#visit-finance-certificate", values: %{credit: "400,00"})
           |> render_submit() =~ "Зачёт сертификата"

    journal = "/admin/organizations/#{org}/branches/#{branch}/journal?view=list&day=#{s.day}"
    assert {:ok, _, paid_html} = live(conn, journal <> "&payment_status=paid")
    assert paid_html =~ "/visits/#{pass_visit}"
    refute paid_html =~ "/visits/#{card_visit}"
    assert {:ok, _, unpaid_html} = live(conn, journal <> "&payment_status=unpaid")
    assert unpaid_html =~ "/visits/#{card_visit}"

    assert card_ui |> form("#visit-finance-cash") |> render_submit() =~ "Оплата на месте"
    assert {:ok, [%{amount_minor: 110_000} = cash]} = Payments.journal(actor, org, branch)

    assert {:ok, payments, _} = live(conn, FinanceLive.path(org, :payments, branch))

    assert payments
           |> form("#finance-filters", %{from: Date.to_iso8601(Date.utc_today() |> Date.add(-1))})
           |> render_submit() =~ "Финансовые операции"

    assert assert_patch(payments) =~ "from="

    assert payments |> element("#finance-row-#{cash.attempt_id}") |> render_click() =~
             "Оформить возврат"

    params = %{
      "values" => %{
        "booking" => "#{card_visit}",
        "amount" => "100",
        "reason" => "Возврат на месте"
      }
    }

    operation_path = assert_patch(payments)
    assert render_submit(payments, "refund", params) =~ "Операция сохранена"
    assert {:ok, remounted, _} = live(conn, operation_path)
    assert render_submit(remounted, "refund", params) =~ "Операция сохранена"
    assert Repo.aggregate(Refund, :count) == 1
    assert Repo.aggregate(CashEntry, :count) == 2

    journal_filters = %{from: cash.inserted_at, until: nil, after_id: 0, source: :cash}

    assert {:ok, %{rows: [^cash, refund], next: nil}} =
             Payments.journal(actor, org, branch, journal_filters)

    assert refund.kind == :refund

    assert {:ok, %{rows: [^refund], next: nil}} =
             Payments.journal(actor, org, branch, %{journal_filters | after_id: cash.id})

    assert {:ok, %{rows: [], next: nil}} =
             Payments.journal(actor, org, branch, %{journal_filters | source: :online})

    assert {:ok, %{rows: [receipt, _]}} =
             Registries.list(actor, org, :receipts, %{branch_id: branch})

    assert {:ok, receipts, _} =
             live(conn, FinanceLive.path(org, :receipts, branch, %{"detail" => receipt.id}))

    assert receipts
           |> form("#finance-receipt", values: %{number: "external-receipt-1"})
           |> render_submit() =~ "external-receipt-1"

    other = studio("stage-seven-other-organization")
    assert {:ok, _} = Organizations.set_blocks(other.operator.id, other.org.id, [:payments])

    assert {:ok, %{rows: [], next: nil}} =
             Payments.journal(other.owner.id, other.org.id, other.branch.id, journal_filters)

    other_conn = staff_conn(other.owner, "different-finance-owner@example.test")

    assert {:ok, _, denied} =
             live(
               other_conn,
               FinanceLive.path(org, :payments, branch, %{"detail" => cash.attempt_id})
             )

    assert denied =~ "Нет доступа"
    refute denied =~ "Возврат на месте"
  end
end
