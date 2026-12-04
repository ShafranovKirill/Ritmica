defmodule Ritmica.EmailIdentityTest do
  use Ritmica.DataCase, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import Ritmica.SchedulingFixtures

  alias Ritmica.{ClientLogin, EmailIdentity, Identity, Mail, Publication, PublicBooking}
  alias Ritmica.ClientLogin.Flow
  alias Ritmica.Mail.SystemDelivery

  @endpoint RitmicaWeb.Endpoint

  defmodule Transport do
    def deliver(envelope) do
      send(self(), {:email, envelope})
      {:accepted, "fixture"}
    end
  end

  defmodule LoginAdapter do
    def start(:sms, _, state, _, code) do
      send(self(), {:phone_code, state, code})
      {:ok, %{}, %{action: "enter_code"}}
    end

    def start(provider, _, _, _, _) when provider in [:vk, :telegram] do
      {:ok, %{}, %{authorization_url: "https://login.example.org"}}
    end

    def verify(provider, _, _, %{"code" => "accepted"}) when provider in [:vk, :telegram] do
      {:ok, %{subject: Atom.to_string(provider) <> "-verified", name: "Returning client"}}
    end
  end

  setup do
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, Transport)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)
  end

  test "registration and login share an account across studios and rotate the public token" do
    first = studio("email-studio-a")
    other = studio("email-studio-b")
    publish!(first)
    publish!(other)

    {:ok, %{token: start}} = ClientLogin.begin(first.org.slug, %{})
    {:ok, %{token: different_browser}} = ClientLogin.begin(first.org.slug, %{})

    {:ok, %{id: id, retry_after: 60}} =
      request(first, start, "register", "  ExAmple@Example.org  ")

    code = mail_code(id, "ExAmple@Example.org")

    assert {:error, :invalid_code} = confirm(first, different_browser, "register", id, code)
    assert {:error, :invalid_code} = confirm(first, start, "login", id, code)

    assert {:ok, %{token: registered, authenticated: true, contact_verified: false}} =
             confirm(first, start, "register", id, code)

    assert {:error, :not_found} = ClientLogin.status(first.org.slug, start)
    assert {:error, :invalid_code} = confirm(first, registered, "register", id, code)
    assert {:error, :not_found} = PublicBooking.history(other.org.slug, registered)

    account_id = flow(registered).account_id
    assert %{address: "ExAmple@Example.org"} = EmailIdentity.address(account_id)
    assert {:ok, []} = PublicBooking.history(first.org.slug, registered)
    assert {:error, :forbidden} = Identity.list_memberships(account_id, first.org.id)

    {:ok, %{token: second}} = ClientLogin.begin(other.org.slug, %{})
    {:ok, %{token: unknown}} = ClientLogin.begin(other.org.slug, %{})

    unknown_body =
      conn(unknown)
      |> post(path(other, "/login/email"), %{purpose: "login", email: "missing@example.org"})
      |> json_response(202)

    known_body =
      conn(second)
      |> post(path(other, "/login/email"), %{purpose: "login", email: "example@example.ORG"})
      |> json_response(202)

    assert %{"data" => %{"id" => known_id, "retry_after" => 60}} = known_body
    assert %{"data" => %{"id" => unknown_id, "retry_after" => 60}} = unknown_body
    assert known_id != unknown_id
    assert {:error, :invalid_code} = confirm(other, unknown, "login", unknown_id, code)

    assert {:ok, %{token: signed_in}} =
             confirm(other, second, "login", known_id, mail_code(known_id, "ExAmple@Example.org"))

    assert account_id == flow(signed_in).account_id
    assert {:ok, []} = PublicBooking.history(other.org.slug, signed_in)
  end

  test "two proofs replace the mailbox, retire previous sessions and notify both addresses" do
    s = studio("email-change")
    publish!(s)

    current = register(s, "Original@example.org")
    another = login(s, "original@example.org")
    account_id = flow(current).account_id
    %{version: old_version} = EmailIdentity.address(account_id)

    assert {:ok, %{id: old_id}} = request(s, current, "change_old", "New@example.org")
    assert {:error, :email_change_failed} = request(s, current, "change_new", nil)

    assert %{address: "Original@example.org", version: ^old_version} =
             EmailIdentity.address(account_id)

    assert {:ok, %{next: "change_new"}} =
             confirm(s, current, "change_old", old_id, mail_code(old_id, "Original@example.org"))

    assert {:ok, %{id: new_id}} = request(s, current, "change_new", nil)

    assert {:ok, %{token: renewed}} =
             confirm(s, current, "change_new", new_id, mail_code(new_id, "New@example.org"))

    assert {:error, :not_found} = ClientLogin.status(s.org.slug, current)
    assert {:error, :not_found} = ClientLogin.status(s.org.slug, another)

    assert {:ok, %{authenticated: true, contact_verified: false}} =
             ClientLogin.status(s.org.slug, renewed)

    assert %{address: "New@example.org", version: new_version} = EmailIdentity.address(account_id)
    assert new_version != old_version

    deliveries =
      Repo.all(from(d in SystemDelivery, where: d.system_purpose == "email_changed"))

    assert length(deliveries) == 2

    for delivery <- deliveries do
      assert :ok = Mail.process(delivery.id)
    end

    assert_received {:email,
                     %{address: "Original@example.org", subject: "Адрес входа в Ritmica изменён"}}

    assert_received {:email,
                     %{address: "New@example.org", subject: "Адрес входа в Ritmica изменён"}}
  end

  test "recovery remains restricted until completion and invitation mail cannot grant a role" do
    s = studio("email-recovery")
    publish!(s)
    previous = Application.get_env(:ritmica, :staff_invitation_url)
    Application.put_env(:ritmica, :staff_invitation_url, "https://staff.example.org/invitations")

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :staff_invitation_url, previous),
        else: Application.delete_env(:ritmica, :staff_invitation_url)
    end)

    prior = register(s, "client@example.org")
    account_id = flow(prior).account_id
    {:ok, %{token: begin}} = ClientLogin.begin(s.org.slug, %{})
    {:ok, %{id: id}} = request(s, begin, "recover", "client@example.org")

    {:ok, %{token: restricted}} =
      confirm(s, begin, "recover", id, mail_code(id, "client@example.org"))

    assert {:error, :not_found} = ClientLogin.status(s.org.slug, restricted)
    assert {:error, :not_found} = PublicBooking.history(s.org.slug, restricted)
    assert {:ok, %{recovery: true}} = EmailIdentity.recovery_profile(s.org.slug, restricted)

    assert {:ok, %{token: restored}} = EmailIdentity.complete_recovery(s.org.slug, restricted)
    assert flow(restored).account_id == account_id
    assert {:error, :not_found} = ClientLogin.status(s.org.slug, prior)

    {:ok, %{id: invitation_id, token: invitation_token}} =
      Identity.invite(s.owner.id, s.org.id, account_id, :admin, [s.branch.id])

    delivery =
      Repo.get_by!(SystemDelivery,
        system_purpose: "staff_invitation",
        system_key: to_string(invitation_id)
      )

    assert :ok = Mail.process(delivery.id)
    assert_received {:email, %{address: "client@example.org", text: text}}

    assert text =~ "https://staff.example.org/invitations?token=" <> invitation_token

    assert {:error, :invalid_invitation} =
             Identity.accept_invitation(s.operator.id, invitation_token)

    assert {:error, :forbidden} = Identity.list_memberships(account_id, s.org.id)
    assert {:ok, %{role: :admin}} = Identity.accept_invitation(account_id, invitation_token)

    assert {:error, :invalid_invitation} =
             Identity.accept_invitation(account_id, invitation_token)
  end

  test "phone, VK and Telegram credentials link email to the existing account" do
    s = studio("email-link")
    publish!(s, %{"telegram" => true})
    previous = Application.get_env(:ritmica, :client_login_adapter)
    Application.put_env(:ritmica, :client_login_adapter, LoginAdapter)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :client_login_adapter, previous),
        else: Application.delete_env(:ritmica, :client_login_adapter)
    end)

    for provider <- [:sms, :vk, :telegram] do
      {:ok, %{token: token}} = ClientLogin.begin(s.org.slug, %{})
      legacy_login(s, token, provider)
      account_id = flow(token).account_id
      email = Atom.to_string(provider) <> "@example.org"

      {:ok, %{id: id}} = request(s, token, "link", email)
      assert {:ok, %{verified: true}} = confirm(s, token, "link", id, mail_code(id, email))

      email_session = login(s, email)
      assert flow(email_session).account_id == account_id

      assert {:error, :recent_authentication_required} =
               EmailIdentity.revoke(s.org.slug, email_session)

      if provider == :sms do
        assert {:ok, %{token: rotated, contact_verified: true}} =
                 EmailIdentity.revoke(s.org.slug, token)

        assert flow(rotated).account_id == account_id
        assert EmailIdentity.address(account_id) == nil
        assert {:error, :not_found} = ClientLogin.status(s.org.slug, email_session)
      end

      if provider == :vk do
        next = "new-vk@example.org"

        assert {:ok, %{id: replacement}} =
                 EmailIdentity.request(
                   s.org.slug,
                   token,
                   %{"purpose" => "change_old", "email" => next, "use_linked_method" => true},
                   {127, 0, 0, 1}
                 )

        assert {:ok, %{token: updated}} =
                 confirm(s, token, "change_new", replacement, mail_code(replacement, next))

        assert flow(updated).account_id == account_id
        assert %{address: ^next} = EmailIdentity.address(account_id)
      end
    end
  end

  defp legacy_login(s, token, :sms) do
    assert {:ok, %{state: state}} =
             ClientLogin.start(s.org.slug, token, :sms, %{"phone" => "+79990001122"})

    assert_received {:phone_code, ^state, code}

    assert {:ok, %{contact_verified: true}} =
             ClientLogin.verify(s.org.slug, token, :sms, state, %{"code" => code})
  end

  defp legacy_login(s, token, provider) when provider in [:vk, :telegram] do
    assert {:ok, %{launch_url: url, state: state}} =
             ClientLogin.start(s.org.slug, token, provider, %{})

    ticket = url |> URI.parse() |> Map.fetch!(:path) |> Path.basename()
    assert {:ok, launched} = ClientLogin.launch(ticket)

    assert {:ok, %{authenticated: true, provider: ^provider}} =
             ClientLogin.oauth_callback(provider, launched.token, %{
               "state" => state,
               "code" => "accepted"
             })
  end

  defp register(s, address), do: sign_in(s, address, address, "register")

  defp login(s, address) do
    credential = Repo.get_by!(EmailIdentity.EmailCredential, normalized: address)
    sign_in(s, address, credential.address, "login")
  end

  defp sign_in(s, input, recipient, purpose) do
    {:ok, %{token: token}} = ClientLogin.begin(s.org.slug, %{})
    {:ok, %{id: id}} = request(s, token, purpose, input)

    assert {:ok, %{token: authenticated}} =
             confirm(s, token, purpose, id, mail_code(id, recipient))

    authenticated
  end

  defp flow(token), do: Repo.get_by!(Flow, token_hash: Ritmica.Channels.Tokens.hash(token))

  defp publish!(s, extra \\ %{}) do
    public!(s)
    settings = Map.put(extra, "email_login", true)
    assert {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, settings)
    assert {:ok, _} = Ritmica.TestFixtures.publish_site(s.operator, s.owner, s.org)
  end

  defp request(s, token, purpose, address) do
    EmailIdentity.request(
      s.org.slug,
      token,
      %{"purpose" => purpose, "email" => address},
      {127, 0, 0, 1}
    )
  end

  defp confirm(s, token, purpose, id, code) do
    EmailIdentity.confirm(s.org.slug, token, %{"purpose" => purpose, "id" => id, "code" => code})
  end

  defp mail_code(id, recipient) do
    delivery = Repo.get_by!(SystemDelivery, system_purpose: "challenge", system_key: id)
    assert :ok = Mail.process(delivery.id)
    assert_received {:email, %{address: ^recipient, text: body}}
    assert [code] = Regex.run(~r/\b\d{6}\b/, body, capture: :first)
    code
  end

  defp conn(token), do: put_req_header(build_conn(), "authorization", "Bearer " <> token)
  defp path(s, suffix), do: "/public/#{s.org.slug}/form" <> suffix
end
