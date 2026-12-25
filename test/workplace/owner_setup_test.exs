defmodule Ritmica.OwnerSetupTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures

  alias Ritmica.{Identity, Organizations}
  alias Ritmica.Organizations.OwnerSetup

  test "a group needs a seat before manual booking is ready" do
    s = provisioned_studio("owner-setup-group-capacity")
    person = performer(s)
    now = DateTime.utc_now()
    day = now |> Ritmica.Scheduling.Calendar.local_date(s.branch) |> Date.add(1)
    s = %{s | day: day}

    assert {:ok, _} = Organizations.set_blocks(s.operator.id, s.org.id, [:group_classes])

    assert {:ok, _} =
             Ritmica.Catalog.update_service(s.owner.id, s.org.id, s.service.id, %{
               capacity: 1,
               service_type: "group"
             })

    shift(s, person)

    assert {:ok, %{group_only?: true, date: nil}} =
             Ritmica.Scheduling.setup_availability(s.owner.id, s.org.id, s.branch.id, now)

    %{sessions: [session]} = series(s, person, [moment(s, ~T[12:00:00])], 1)

    assert {:ok, %{date: ^day}} =
             Ritmica.Scheduling.setup_availability(s.owner.id, s.org.id, s.branch.id, now)

    assert {:ok, [_]} =
             Ritmica.Bookings.book(s.owner.id, s.org.id, "seat-for-setup", s.customer.id, [
               %{branch_id: s.branch.id, session_id: session.id}
             ])

    assert {:ok, %{date: nil}} =
             Ritmica.Scheduling.setup_availability(s.owner.id, s.org.id, s.branch.id, now)
  end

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
