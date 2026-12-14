defmodule Ritmica.EmailChallengesTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import Ritmica.SchedulingFixtures

  alias Ritmica.{
    ClientLogin,
    EmailChallenges,
    EmailContacts,
    Mail,
    Notifications,
    Publication,
    PublicBooking
  }

  alias Ritmica.EmailChallenges.Attempt
  alias Ritmica.Mail.SystemDelivery
  alias Ritmica.Scheduling.Booking

  @endpoint RitmicaWeb.Endpoint

  defmodule Adapter do
    def deliver(envelope) do
      send(self(), {:mail, envelope})
      Process.get(:email_outcome, {:accepted, "postbox-reference"})
    end
  end

  setup do
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, Adapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)

    s = studio("challenge-studio")
    trainer = performer(s)
    shift(s, trainer)
    public!(s)
    assert {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{"form_type" => nil})
    assert {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)
    assert {:ok, %{token: token}} = ClientLogin.begin(s.org.slug, %{})

    %{studio: s, token: token, trainer: trainer}
  end

  test "a guest receives visit email only after proving control and can revoke consent", %{
    studio: s,
    token: token,
    trainer: trainer
  } do
    assert {:ok, _} = Notifications.configure(s.owner.id, s.org.id, :confirmed, :email, true)

    assert {:ok, %{id: id, retry_after: 60}} =
             EmailContacts.request(
               s.org.slug,
               token,
               %{"email" => "Guest+R@Example.org", "consent" => true},
               {127, 0, 0, 1}
             )

    assert {:error, {:rate_limited, _}} =
             EmailContacts.request(
               s.org.slug,
               token,
               %{"email" => "guest+r@example.org", "consent" => true},
               {127, 0, 0, 1}
             )

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert %{"delivery_id" => _, "organization_id" => org_id, "version" => 1} = job.args
    assert org_id == s.org.id
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:mail, %{address: "Guest+R@Example.org", text: text}}

    [code] = Regex.run(~r/\b\d{6}\b/, text)
    wrong = if code == "123456", do: "654321", else: "123456"

    assert {:error, :invalid_code} =
             EmailContacts.confirm(s.org.slug, token, %{"id" => id, "code" => wrong})

    assert Repo.get!(Attempt, id).tries == 1

    assert {:ok, %{token: other_token}} = ClientLogin.begin(s.org.slug, %{})

    assert {:error, :invalid_code} =
             EmailContacts.confirm(s.org.slug, other_token, %{"id" => id, "code" => code})

    assert {:ok, %{verified: true}} =
             EmailContacts.confirm(s.org.slug, token, %{"id" => id, "code" => code})

    assert {:error, :invalid_code} =
             EmailContacts.confirm(s.org.slug, token, %{"id" => id, "code" => code})

    starts_at = moment(s, ~T[11:00:00])

    attrs = %{
      "name" => "Guest",
      "phone" => "+79991234567",
      "requests" => [
        %{
          "branch_id" => s.branch.id,
          "service_id" => s.service.id,
          "performer_id" => trainer.id,
          "starts_at" => DateTime.to_iso8601(starts_at)
        }
      ]
    }

    assert {:ok, [booking_id]} = PublicBooking.book(s.org.slug, token, "guest-email", attrs)
    assert {:ok, [^booking_id]} = PublicBooking.book(s.org.slug, token, "guest-email", attrs)
    booking = Repo.get!(Booking, booking_id)
    assert %{address: "Guest+R@Example.org"} = EmailContacts.for_booking(booking)

    assert {:ok, %{verified: false}} = EmailContacts.disable(s.org.slug, token)
    assert EmailContacts.for_booking(booking) == nil
    assert [notification] = all_enqueued(worker: Notifications.Worker)
    assert :ok = Notifications.Worker.perform(notification)
    refute_receive {:mail, _}
  end

  test "every response shares the same issue contract and non-deliverable codes never send", %{
    studio: s,
    token: token
  } do
    assert {:ok, %{id: id, retry_after: 60}} =
             ClientLogin.with_flow(s.org.slug, token, fn flow, _, _ ->
               scope = %{flow_id: flow.id, organization_id: s.org.id, account_id: nil}

               EmailChallenges.issue(
                 scope,
                 "email_login",
                 "mail@example.org",
                 {127, 0, 0, 1},
                 false
               )
             end)

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    refute_receive {:mail, _}

    assert %{status: "skipped", email_payload: nil} =
             Repo.get!(SystemDelivery, job.args["delivery_id"])

    assert Repo.get!(Attempt, id).status == "pending"
  end

  test "system mail retries explicit temporary rejection, clears secrets, and applies a receipt once" do
    assert {:ok, %{id: id}} =
             Mail.enqueue("test_mail", "first", "mail@example.org", "Test", "Test", "<p>Test</p>")

    assert {:ok, _} =
             Mail.enqueue("test_mail", "first", "mail@example.org", "Test", "Test", "<p>Test</p>")

    assert [job] = all_enqueued(worker: Mail.Worker)
    assert Repo.aggregate(from(d in SystemDelivery, where: d.system_key == "first"), :count) == 1

    Process.put(:email_outcome, :temporary)
    assert {:snooze, 30} = Mail.Worker.perform(job)
    assert_receive {:mail, %{id: ^id}}
    assert %{status: "pending", email_attempts: 1} = Repo.get!(SystemDelivery, id)

    Process.delete(:email_outcome)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:mail, %{id: ^id}}

    assert %{status: "accepted", email_payload: nil, email_attempts: 2} =
             Repo.get!(SystemDelivery, id)

    assert {:ok, :recorded} = Mail.confirm_delivery(id, "different-receipt-id")
    assert {:ok, :ignored} = Mail.confirm_delivery(id, "different-receipt-id")

    assert %{
             status: "delivered",
             provider_id: "postbox-reference",
             email_postbox_id: "different-receipt-id"
           } =
             Repo.get!(SystemDelivery, id)

    assert {:error, :forbidden} = Mail.delivery_audit(account().id, id)
    assert {:ok, records} = Mail.delivery_audit(operator().id, id)

    assert Enum.map(records, & &1.status) ==
             ~w(pending sending pending sending accepted delivered)
  end

  test "only an authenticated Postbox event with a matching identity and message reference can resolve an unknown send" do
    token = String.duplicate("r", 40)
    previous = Application.get_env(:ritmica, :postbox_reports)

    Application.put_env(:ritmica, :postbox_reports, %{
      token: token,
      identity_id: "ritmica-address"
    })

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :postbox_reports, previous),
        else: Application.delete_env(:ritmica, :postbox_reports)
    end)

    assert {:ok, %{id: id}} =
             Mail.enqueue(
               "test_mail",
               "unknown",
               "mail@example.org",
               "Test",
               "Test",
               "<p>Test</p>"
             )

    Process.put(:email_outcome, :unknown)
    assert [job] = all_enqueued(worker: Mail.Worker)
    assert :ok = Mail.Worker.perform(job)
    assert_receive {:mail, %{id: ^id}}
    assert :ok = Mail.Worker.perform(job)
    refute_receive {:mail, _}
    assert Repo.get!(SystemDelivery, id).status == "unknown"

    path = "/mail/postbox/events"

    params = %{
      "eventType" => "Delivery",
      "mail" => %{
        "identityId" => "ritmica-address",
        "messageId" => "smtp-mail-id",
        "headers" => [%{"name" => "Message-ID", "value" => Mail.message_id(id)}]
      }
    }

    assert %{status: 404} = post(build_conn(), path, params)
    assert Repo.get!(SystemDelivery, id).status == "unknown"

    send_report = fn payload ->
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> post(path, payload)
    end

    wrong = put_in(params, ["mail", "headers", Access.at(0), "value"], "<#{id}@mail.ritmica.pro>")
    assert %{status: 204} = send_report.(wrong)
    assert Repo.get!(SystemDelivery, id).status == "unknown"

    assert %{status: 204} = send_report.(params)
    assert %{status: "delivered", provider_id: "smtp-mail-id"} = Repo.get!(SystemDelivery, id)
    assert %{status: 204} = send_report.(params)
  end
end
