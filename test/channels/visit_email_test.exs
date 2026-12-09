defmodule Ritmica.VisitEmailTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo

  import Ecto.Changeset
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Bookings, Notifications, Publication, Repo}
  alias Ritmica.EmailContacts.Preference
  alias Ritmica.Notifications.{Delivery, Worker}
  alias Ritmica.Payments.{Attempt, Refund}
  alias Ritmica.Scheduling.{Booking, Event}

  defmodule MailAdapter do
    def deliver(envelope) do
      send(self(), {:email, envelope, Repo.in_transaction?()})
      Process.get(:visit_email_result, {:accepted, "smtp-visit-1"})
    end
  end

  setup do
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, MailAdapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)

    :ok
  end

  test "confirmed visit email uses the versioned contact outside the transaction" do
    studio = studio("visit-email")
    trainer = performer(studio)
    shift(studio, trainer)
    public!(studio)
    publish(studio)
    preference = email_preference(studio)

    assert {:ok, _} =
             Notifications.configure(studio.owner.id, studio.org.id, :confirmed, :email, true)

    book(studio, trainer, "visit-email-1")
    assert [job] = all_enqueued(worker: Worker)
    assert {:snooze, 60} = Worker.perform(job)

    assert_receive {:email, envelope, false}
    assert envelope.address == "client@example.test"
    assert envelope.subject == "Вы записаны в #{studio.org.name}"
    assert envelope.text =~ "visit-email"
    delivery = Repo.one!(Delivery)
    assert delivery.status == :accepted
    assert delivery.recipient_version == preference.version
    assert delivery.email_recipient == "***@example.test"

    assert {:ok, :recorded} =
             Ritmica.Mail.report_delivery(delivery.id, "smtp-visit-1", "delivered")

    assert Repo.reload!(delivery).status == :delivered
  end

  test "changed contact version suppresses a queued email" do
    studio = studio("visit-email-stale")
    trainer = performer(studio)
    shift(studio, trainer)
    public!(studio)
    publish(studio)
    preference = email_preference(studio)

    assert {:ok, _} =
             Notifications.configure(studio.owner.id, studio.org.id, :confirmed, :email, true)

    book(studio, trainer, "visit-email-stale-1")
    Repo.update!(change(preference, version: Ecto.UUID.generate()))
    assert [job] = all_enqueued(worker: Worker)
    assert :ok = Worker.perform(job)
    refute_receive {:email, _, _}

    delivery = Repo.one!(Delivery)
    assert delivery.status == :skipped
  end

  test "email cannot be configured for CRM campaign deliveries" do
    studio = studio("visit-email-campaign")

    assert {:error, :invalid_channel} =
             Notifications.configure(studio.owner.id, studio.org.id, :campaign, :email, true)
  end

  test "temporary email failures stop after four sends" do
    studio = studio("visit-email-retries")
    trainer = performer(studio)
    shift(studio, trainer)
    public!(studio)
    publish(studio)
    email_preference(studio)

    assert {:ok, _} =
             Notifications.configure(studio.owner.id, studio.org.id, :confirmed, :email, true)

    book(studio, trainer, "visit-email-retry-1")
    delivery = Repo.one!(Delivery)
    Process.put(:visit_email_result, :temporary)

    for _attempt <- 1..4 do
      assert {:snooze, 60} = Notifications.process(studio.org.id, delivery.id)
      assert_receive {:email, _, false}
    end

    assert :ok = Notifications.process(studio.org.id, delivery.id)
    assert Repo.reload!(delivery).status == :failed
    refute_receive {:email, _, _}
  end

  test "refund email displays only the verified share in major units and holds unverifiable completion" do
    studio = studio("refund-email")
    trainer = performer(studio)
    shift(studio, trainer)
    public!(studio)
    publish(studio)
    email_preference(studio)
    id = book(studio, trainer, "refund-email-booking")
    booking = Repo.get!(Booking, id)

    assert {:ok, _} =
             Notifications.configure(
               studio.owner.id,
               studio.org.id,
               :refund_completed,
               :email,
               true
             )

    attempt =
      Repo.insert!(%Attempt{
        organization_id: studio.org.id,
        customer_id: studio.customer.id,
        reference: Ecto.UUID.generate(),
        status: :succeeded,
        kind: :cash,
        amount_minor: 50_000,
        currency: "RUB"
      })

    record_refund = fn key, amount ->
      refund =
        Repo.insert!(%Refund{
          organization_id: studio.org.id,
          attempt_id: attempt.id,
          reference: Ecto.UUID.generate(),
          status: :succeeded,
          amount_minor: 50_000,
          operation: key,
          reason: "fixture"
        })

      {:ok, event} =
        Event.record(
          booking,
          {:staff, studio.owner.id},
          :refund_completed,
          nil,
          nil,
          refund.id,
          amount
        )

      Repo.get_by!(Delivery, event_id: event.id)
    end

    verified = record_refund.("known-share", 12_345)
    assert {:snooze, 60} = Notifications.process(studio.org.id, verified.id)
    assert_receive {:email, envelope, false}
    assert envelope.text =~ "123.45 RUB"
    assert envelope.html =~ "123.45 RUB"
    refute envelope.text =~ "500.00 RUB"

    unverified = record_refund.("unknown-share", nil)
    assert :ok = Notifications.process(studio.org.id, unverified.id)
    assert %{status: :skipped, email_result: "refund_share_unverified"} = Repo.reload!(unverified)
    refute_receive {:email, _, _}
  end

  defp email_preference(studio) do
    Repo.insert!(%Preference{
      customer_id: studio.customer.id,
      organization_id: studio.org.id,
      choice: "local",
      address: "client@example.test",
      version: Ecto.UUID.generate(),
      consent_version: "service-email-v1"
    })
  end

  defp publish(studio) do
    assert {:ok, _} = Publication.save_draft(studio.owner.id, studio.org.id, %{})
    assert {:ok, _} = Ritmica.TestFixtures.publish_site(studio.operator, studio.owner, studio.org)
  end

  defp book(studio, trainer, key) do
    at = selection(studio, moment(studio, ~T[11:00:00]), trainer)

    assert {:ok, [booking]} =
             Bookings.book(studio.owner.id, studio.org.id, key, studio.customer.id, [at])

    booking
  end
end
