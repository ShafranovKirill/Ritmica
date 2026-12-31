defmodule Ritmica.JournalBookingTest do
  use Ritmica.DataCase, async: true
  import Ritmica.SchedulingFixtures
  import Ecto.Query, only: [from: 2]

  alias Ritmica.{Bookings, Certificates, Organizations, Payments, Workplace}
  alias RitmicaWeb.JournalBooking

  setup do
    s = studio("quick-visit")
    trainer = performer(s)
    shift(s, trainer)

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [:payments, :passes_and_gift_cards])

    {:ok, [id]} =
      Bookings.book(s.owner.id, s.org.id, "book", s.customer.id, [
        selection(s, moment(s, ~T[10:00:00]), trainer)
      ])

    %{s: s, id: id}
  end

  test "quick statuses honor visit revision and attendance windows", %{s: s, id: id} do
    {:ok, details} = JournalBooking.details(s.owner.id, s.org.id, id)
    assert details.durationMinutes == 30
    assert details.customer == s.customer.name
    assert details.allowed == ["waiting", "acknowledged"]
    assert details.status == :waiting

    params = %{"revision" => details.revision, "key" => details.key, "status" => "acknowledged"}
    assert {:ok, _} = JournalBooking.change_status(s.owner.id, s.org.id, id, params)
    assert {:ok, changed} = JournalBooking.details(s.owner.id, s.org.id, id)
    assert changed.status == :acknowledged

    assert {:error, {:stale, _}} =
             JournalBooking.change_status(s.owner.id, s.org.id, id, %{
               params
               | "key" => changed.key,
                 "status" => "waiting"
             })

    params = %{
      "revision" => changed.revision,
      "key" => Workplace.random_token(),
      "status" => "no_show",
      "reason" => "Неявка клиента"
    }

    assert {:error, :too_early} = JournalBooking.change_status(s.owner.id, s.org.id, id, params)
  end

  test "an automatically counted visit still accepts a no-show the next day", %{s: s, id: id} do
    past = DateTime.add(DateTime.utc_now(), -26, :hour)

    Repo.update_all(from(b in Ritmica.Scheduling.Booking, where: b.id == ^id),
      set: [starts_at: past, ends_at: DateTime.add(past, 30, :minute)]
    )

    assert {:ok, %{status: :arrived, revision: rev, key: key, allowed: ["no_show"]}} =
             JournalBooking.details(s.owner.id, s.org.id, id)

    params = %{"revision" => rev, "key" => key, "status" => "no_show", "reason" => ""}

    assert {:error, :invalid_reason} =
             JournalBooking.change_status(s.owner.id, s.org.id, id, params)

    assert {:ok, [^id]} =
             JournalBooking.change_status(s.owner.id, s.org.id, id, %{
               params
               | "reason" => "Неявка клиента"
             })

    assert {:ok, %{status: :no_show, allowed: [], due: "0 ₽"}} =
             JournalBooking.details(s.owner.id, s.org.id, id)
  end

  test "quick balance includes partial certificate and only exposes payment data to permitted staff",
       %{s: s, id: id} do
    {:ok, card} =
      Certificates.issue(s.owner.id, s.org.id, "issue", s.customer.id, 100_000, "RUB", %{
        expires_on: s.day,
        partial: true,
        combine: true
      })

    {:ok, _} = Certificates.redeem(s.owner.id, s.org.id, "redeem", card.id, id, 50_000)

    assert {:ok, %{total: "1 500 ₽", due: "1 000 ₽"}} =
             JournalBooking.details(s.owner.id, s.org.id, id)

    {:ok, _} = Payments.charge(s.owner.id, s.org.id, "charge", [id], :cash)
    assert {:ok, %{due: "0 ₽"}} = JournalBooking.details(s.owner.id, s.org.id, id)

    admin = account("Administrator")
    grant(s.owner, s.org, admin, :admin, [s.branch])
    assert {:ok, %{total: "1 500 ₽", due: nil}} = JournalBooking.details(admin.id, s.org.id, id)
  end
end
