defmodule Ritmica.EmailConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Ritmica.TestFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{ClientLogin, EmailContacts, EmailIdentity, Organizations, Publication, Repo}
  alias Ritmica.Tokens
  alias Ritmica.ClientLogin.Flow
  alias Ritmica.EmailIdentity.EmailCredential
  alias Ritmica.Mail.SystemDelivery

  test "concurrent confirmations cannot attach one mailbox to two accounts" do
    suffix = Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)
    slug = "email-race-" <> suffix
    address = "race-" <> suffix <> "@example.org"

    {operator_id, owner_id, org_id, claims} =
      unboxed(fn ->
        operator = operator()
        %{org: org, owner: owner} = business(operator, slug)
        {:ok, _} = Organizations.set_blocks(operator.id, org.id, [:online_booking])
        {:ok, _} = Publication.save_draft(owner.id, org.id, %{"email_login" => true})
        {:ok, _} = publish_site(operator, owner, org)

        claims =
          for index <- 1..2 do
            claimant = account("Claimant #{index}")
            {:ok, %{token: token}} = ClientLogin.begin(slug, %{})
            flow = Repo.get_by!(Flow, token_hash: Tokens.hash(token))

            Repo.update!(
              Ecto.Changeset.change(flow,
                account_id: claimant.id,
                authentication_method: :phone,
                authenticated_at: DateTime.utc_now()
              )
            )

            {:ok, %{id: id}} =
              EmailIdentity.request(
                slug,
                token,
                %{"purpose" => "link", "email" => address},
                {127, 0, 0, index}
              )

            delivery = Repo.get_by!(SystemDelivery, system_purpose: "challenge", system_key: id)

            {:ok, encoded} =
              Ritmica.SealedPayload.open("mail:challenge:" <> id, delivery.email_payload)

            payload = Jason.decode!(encoded)
            [code] = Regex.run(~r/\b\d{6}\b/, payload["text"], capture: :first)
            %{token: token, id: id, code: code, account_id: claimant.id, delivery_id: delivery.id}
          end

        {operator.id, owner.id, org.id, claims}
      end)

    on_exit(fn ->
      unboxed(fn -> cleanup(operator_id, owner_id, org_id, claims) end)
    end)

    results =
      concurrently(claims, fn claim ->
        EmailIdentity.confirm(slug, claim.token, %{
          "purpose" => "link",
          "id" => claim.id,
          "code" => claim.code
        })
      end)

    assert Enum.count(results, &match?({:ok, %{verified: true}}, &1)) == 1
    assert {:error, :email_change_failed} in results

    unboxed(fn ->
      assert Repo.aggregate(from(e in EmailCredential, where: e.normalized == ^address), :count) ==
               1

      for claim <- claims do
        assert {:ok, %{authenticated: true}} = ClientLogin.status(slug, claim.token)
      end
    end)
  end

  test "two independent transactions can consume one verified service code only once" do
    suffix = Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)
    slug = "service-email-race-" <> suffix

    {operator_id, owner_id, org_id, claim} =
      unboxed(fn ->
        operator = operator()
        %{org: org, owner: owner} = business(operator, slug)
        {:ok, _} = Organizations.set_blocks(operator.id, org.id, [:online_booking])
        {:ok, _} = Publication.save_draft(owner.id, org.id, %{})
        {:ok, _} = publish_site(operator, owner, org)
        {:ok, %{token: token}} = ClientLogin.begin(slug, %{})

        {:ok, %{id: id}} =
          EmailContacts.request(
            slug,
            token,
            %{"email" => "service-" <> suffix <> "@example.org", "consent" => true},
            {127, 0, 1, 1}
          )

        delivery = Repo.get_by!(SystemDelivery, system_purpose: "challenge", system_key: id)

        {:ok, encoded} =
          Ritmica.SealedPayload.open("mail:challenge:" <> id, delivery.email_payload)

        [code] = Regex.run(~r/\b\d{6}\b/, Jason.decode!(encoded)["text"], capture: :first)

        {operator.id, owner.id, org.id,
         %{id: id, code: code, token: token, account_id: owner.id, delivery_id: delivery.id}}
      end)

    on_exit(fn ->
      unboxed(fn -> cleanup(operator_id, owner_id, org_id, [claim]) end)
    end)

    results =
      concurrently([claim, claim], fn same_claim ->
        EmailContacts.confirm(slug, same_claim.token, %{
          "id" => same_claim.id,
          "code" => same_claim.code
        })
      end)

    assert Enum.frequencies(results) == %{
             {:ok, %{verified: true}} => 1,
             {:error, :invalid_code} => 1
           }
  end

  defp concurrently(claims, confirm) do
    parent = self()

    tasks =
      for claim <- claims do
        Task.async(fn ->
          unboxed(fn ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(parent, {:ready, self(), backend})
            assert_receive :confirm, 5000

            confirm.(claim)
          end)
        end)
      end

    backends =
      for %{pid: pid} <- tasks do
        assert_receive {:ready, ^pid, backend}, 5000
        backend
      end

    assert length(Enum.uniq(backends)) == 2
    Enum.each(tasks, &send(&1.pid, :confirm))
    Task.await_many(tasks)
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp cleanup(operator_id, owner_id, org_id, claims) do
    attempts = Enum.map(claims, & &1.id)
    deliveries = Enum.map(claims, & &1.delivery_id)
    delivery_strings = Enum.map(deliveries, &to_string/1)
    accounts = [operator_id, owner_id | Enum.map(claims, & &1.account_id)]

    Repo.delete_all(
      from(j in Oban.Job,
        where:
          fragment("?->>'attempt_id'", j.args) in ^attempts or
            fragment("?->>'delivery_id'", j.args) in ^delivery_strings
      )
    )

    Repo.delete_all(from(d in SystemDelivery, where: d.id in ^deliveries))

    Repo.update_all(from(o in Ritmica.Organizations.Organization, where: o.id == ^org_id),
      set: [primary_form_id: nil]
    )

    Repo.update_all(from(p in Ritmica.Publication.Page, where: p.organization_id == ^org_id),
      set: [version_id: nil]
    )

    for table <-
          ~w(email_audit_events client_flows publication_versions publications
            audit_events invitation_branches membership_branches invitations memberships branches) do
      Repo.delete_all(from(row in table, where: row.organization_id == ^org_id))
    end

    Repo.delete_all(from(a in Ritmica.Audit, where: a.actor_id in ^accounts))
    Repo.delete_all(from(o in Ritmica.Organizations.Organization, where: o.id == ^org_id))
    Repo.delete_all(from(a in Ritmica.Identity.Account, where: a.id in ^accounts))
  end
end
