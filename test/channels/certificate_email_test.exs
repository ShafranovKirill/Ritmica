defmodule Ritmica.CertificateEmailTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Certificates, EmailContacts, Mail, Organizations}
  alias Organizations.OwnerSetup

  defmodule Transport do
    def deliver(message) do
      send(self(), {:certificate, message})
      {:accepted, "test-certificate-email"}
    end
  end

  test "certificate shares the validated organization logo and mails the current recipient once" do
    s = studio()
    org = s.org.id

    Repo.get!(OwnerSetup, org)
    |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
    |> Repo.update!()

    logo = File.read!("priv/static/brand/exports/png/ritmica-symbol-light-128.png")
    attrs = %{owner_kind: "individual", logo_data: logo}
    assert {:error, :forbidden} = OwnerSetup.update_profile(account().id, org, 1, attrs)
    assert {:ok, profile} = OwnerSetup.update_profile(s.owner.id, org, 1, attrs)
    assert {:error, _} = OwnerSetup.update_profile(s.owner.id, org, 2, %{logo_data: "invalid"})

    assert {:error, _} =
             OwnerSetup.update_profile(s.owner.id, org, 2, %{
               logo_data: :binary.copy("x", 5 * 1024 * 1024 + 1)
             })

    {:ok, _} = Organizations.set_blocks(s.operator.id, org, [:passes_and_gift_cards])
    previous = Application.get_env(:ritmica, :mail_adapter)
    Application.put_env(:ritmica, :mail_adapter, Transport)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ritmica, :mail_adapter, previous),
        else: Application.delete_env(:ritmica, :mail_adapter)
    end)

    pref =
      Repo.insert!(%EmailContacts.Preference{
        organization_id: org,
        customer_id: s.customer.id,
        choice: "local",
        address: "certificate@example.test",
        version: Ecto.UUID.generate(),
        consent_version: "service-email-v1"
      })

    issue = fn key ->
      Certificates.issue(s.owner.id, org, key, s.customer.id, 50000, "RUB", %{
        expires_on: nil,
        partial: false,
        combine: false
      })
    end

    assert {:ok, card} = issue.("first")
    assert card.policy["logo"] == profile.logo_url
    assert {:ok, ^card} = issue.("first")
    delivery = Repo.one!(Mail.SystemDelivery)
    Mail.process(org, delivery.id)
    assert_received {:certificate, mail}
    assert mail.html =~ profile.logo_url
    assert mail.address == pref.address
    assert mail.text =~ "500,00 RUB"
    Mail.process(org, delivery.id)
    refute_received {:certificate, _}
    assert {:ok, second} = issue.("second")
    Repo.update!(Ecto.Changeset.change(pref, version: Ecto.UUID.generate()))
    old = Repo.get_by!(Mail.SystemDelivery, system_key: "#{org}:#{second.id}")
    Mail.process(org, old.id)
    assert Repo.get!(Mail.SystemDelivery, old.id).status == "skipped"
    refute_received {:certificate, _}
  end
end
