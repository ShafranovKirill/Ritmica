defmodule Ritmica.MasterProWorkplaceTest do
  use Ritmica.DataCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Ritmica.SchedulingFixtures
  import Ritmica.WorkplaceFixtures, only: [capture_workplace_mail: 0, staff_conn: 2]

  alias Ritmica.Organizations.OwnerSetup
  @endpoint RitmicaWeb.Endpoint
  setup do: capture_workplace_mail()

  test "a Pro cash card uses posted sales, filters and a named preset" do
    alias Ritmica.{Certificates, Organizations}
    alias Ritmica.Reports.Boards
    s = studio("board-presentation")
    actor = s.owner.id
    org = s.org.id
    Repo.update!(Ecto.Changeset.change(s.org, mode: :pro))

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, org, [
        :reports_and_payroll,
        :passes_and_gift_cards,
        :payments
      ])

    {:ok, _} =
      Certificates.sell(actor, org, "sale", s.customer.id, 150_000, "RUB", %{
        expires_on: nil,
        partial: true,
        combine: true
      })

    {:ok, board} = Boards.create(actor, org, "Касса")

    {:ok, _} =
      Boards.save(actor, org, board.id, board.revision, %{
        cards: [%{"number" => 4, "width" => "full", "hidden" => false}]
      })

    {:ok, view, _} =
      live(
        staff_conn(s.owner, "board-view@example.test"),
        "/admin/organizations/#{org}/network/analytics/network"
      )

    assert has_element?(view, "#report-placement-4", "1 500 ₽")
    assert has_element?(view, "#report-trend-4 meter")
    render_change(form(view, "form[phx-change=filter-board]"), %{"cash_kinds" => "refund"})
    refute has_element?(view, "#report-trend-4 meter")
    render_submit(form(view, "form[phx-submit=save-preset]"), %{"name" => "Возвраты"})

    assert {:ok, %{board: %{presets: %{"Возвраты" => %{"cash_kinds" => ["refund"]}}}}} =
             Boards.read(actor, org, board.id)
  end

  test "a Pro performer can choose a service and read calculated slots for their own shift" do
    s = studio("pro-journal-filter")
    person = performer(s)
    shift(s, person)
    profile = Repo.get!(OwnerSetup, s.org.id)

    Repo.update!(
      Ecto.Changeset.change(profile, setup_owner_id: s.owner.id, setup_step: :complete)
    )

    Repo.update!(Ecto.Changeset.change(s.org, mode: :pro))
    employee = account("Тренер")
    grant(s.owner, s.org, employee, :performer, [s.branch])

    {:ok, _} =
      Ritmica.Catalog.link_performer_account(s.owner.id, s.org.id, person.id, employee.id)

    conn = staff_conn(employee, "pro-filter@example.test")

    path =
      "/admin/organizations/#{s.org.id}/branches/#{s.branch.id}/journal?mode=windows&day=#{s.day}"

    {:ok, view, _} = live(conn, path)
    assert has_element?(view, ".journal-mode", "План")
    refute has_element?(view, "#window-create-menu [phx-click=window-new]")

    render_submit(form(view, "#window-service-filter form"), %{
      "all" => "",
      "ids" => [to_string(s.service.id)]
    })

    assert_patch(view)
    assert has_element?(view, "#window-service-filter input[value='#{s.service.id}'][checked]")
    assert has_element?(view, ".window-starts span", person.name)
  end
end
