defmodule Ritmica.OwnerSetupTest do
  use Ritmica.DataCase, async: false

  alias Ritmica.{Identity, Organizations}
  alias Ritmica.Organizations.OwnerSetup

  for mode <- ["pro", "master"] do
    @mode mode
    test "#{mode} owner resumes after login and completes once with current permissions" do
      op = operator().id
      attrs = %{"mode" => @mode, "email" => "owner-setup@example.test", "name" => "Новая студия"}
      password = "Example-setup-12345"
      {:ok, org} = OwnerSetup.provision(op, "new", attrs, password)
      assert {:ok, ^org} = OwnerSetup.provision(op, "new", attrs, password)

      assert {:error, :idempotency_conflict} =
               OwnerSetup.provision(op, "new", %{attrs | "name" => "Other"}, password)

      owner = Repo.get!(OwnerSetup, org).setup_owner_id
      assert {:ok, [%{setup_pending: true}]} = Organizations.list_for_account(owner)

      assert {:error, {:invalid_field, :mode}} =
               OwnerSetup.provision(op, "missing", Map.delete(attrs, "mode"), password)

      other = if @mode == "master", do: "pro", else: "master"

      assert {:error, :idempotency_conflict} =
               OwnerSetup.provision(op, "new", Map.put(attrs, "mode", other), password)

      assert {:error, :forbidden} = OwnerSetup.get(account().id, org)

      assert_raise Postgrex.Error, ~r/immutable/, fn ->
        Repo.query!("UPDATE organizations SET mode=$1 WHERE id=$2", [other, org],
          mode: :savepoint
        )
      end

      assert {:ok, %{setup_revision: 2}} = OwnerSetup.get(owner, org)
      profile = %{"name" => "Моя студия", "owner_kind" => "legal_entity"}
      assert {:error, %Ecto.Changeset{errors: errors}} = OwnerSetup.finish(owner, org, 2, profile)
      assert errors[:tax_id]
      profile = Map.put(profile, "tax_id", "1234567890")
      assert {:ok, %{setup_step: :complete}} = OwnerSetup.finish(owner, org, 2, profile)
      assert {:ok, %{setup_step: :complete}} = OwnerSetup.finish(owner, org, 2, profile)

      assert {:error, :idempotency_conflict} =
               OwnerSetup.finish(owner, org, 2, %{profile | "name" => "Other"})

      assert {:ok, [%{setup_pending: false, policy_admin: false}]} =
               Organizations.list_for_account(owner)

      assert {:error, :forbidden} = Identity.update_role(owner, org, :admin, %{}, :any)
      assert {:ok, :admin} = Identity.update_role(op, org, :admin, %{}, :any)
      next = if @mode == "pro", do: :create_branch, else: :create_service

      assert {:ok, %{next: ^next, organization_ready?: true, published?: false}} =
               OwnerSetup.progress(owner, org)

      assert {:ok, branches} = Organizations.list_branches(owner, org)

      if @mode == "pro" do
        assert branches == []

        assert {:error, changes} =
                 Organizations.create_branch(owner, org, %{name: "Без адреса", time_zone: "UTC"})

        assert changes.errors[:address]

        assert {:error, changes} =
                 Ritmica.Catalog.create_service(owner, org, %{
                   name: "Без категории",
                   duration_minutes: 20
                 })

        assert changes.errors[:category_id]

        assert {:ok, %{default: true}} =
                 Organizations.create_branch(owner, org, %{
                   name: "Локация",
                   address: "Адрес локации",
                   time_zone: "Europe/Moscow"
                 })
      else
        assert [%{default: true} = branch] = branches

        assert {:ok, _} =
                 Organizations.save_owner_setup(op, org, 3, %{
                   "time_zone" => branch.time_zone,
                   "previous_zone" => branch.time_zone,
                   "vk_url" => "https://vk.com/master"
                 })

        assert {:ok, %{vk_url: "https://vk.com/master"}} =
                 Organizations.get_branch(owner, org, branch.id)

        assert {:error, :mode_restricted} =
                 Ritmica.Catalog.create_performer(owner, org, %{name: "Второй мастер"})

        assert [%{account_id: ^owner}] =
                 Repo.all(Ritmica.Catalog.Performer,
                   prefix: Ritmica.OrganizationStorage.studio_prefix(org)
                 )
      end
    end
  end
end
