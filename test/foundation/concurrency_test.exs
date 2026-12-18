defmodule Ritmica.FoundationConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Ritmica.TestFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Identity, OrganizationStorage, Organizations, Repo, SiteAddresses}
  alias Ritmica.Organizations.Organization

  test "one transaction executes and its competitor replays the committed result" do
    {op, recipient} = unboxed(fn -> {operator(), account()} end)
    on_exit(fn -> unboxed(fn -> clean_up(op.id, recipient.id) end) end)

    {:ok, org} =
      unboxed(fn ->
        Organizations.create(op.id, "race", %{name: "Race", slug: "race-#{op.id}"}, %{
          name: "Main",
          time_zone: "Europe/Moscow"
        })
      end)

    parent = self()

    results =
      concurrent(fn ->
        OrganizationStorage.run(org.id, fn ->
          Ritmica.Command.run(
            org.id,
            "race",
            "same",
            %{a: 1},
            fn ->
              send(parent, :executed)
              {:ok, [17]}
            end,
            fn ids ->
              send(parent, :replayed)
              {:ok, ids}
            end
          )
        end)
      end)

    assert [{:ok, [17]}, {:ok, [17]}] = results
    assert_received :executed
    assert_received :replayed

    unboxed(fn ->
      assert {:ok, %{"booking_ids" => [17]}} =
               OrganizationStorage.run(org.id, fn ->
                 {:ok,
                  Repo.get_by!(Ritmica.Command,
                    organization_id: org.id,
                    operation: "race",
                    key: "same"
                  ).result}
               end)
    end)
  end

  test "concurrent onboarding retries and invitation acceptance commit once" do
    {operator, recipient} = unboxed(fn -> {operator(), account()} end)
    on_exit(fn -> unboxed(fn -> clean_up(operator.id, recipient.id) end) end)

    attrs = %{name: "Concurrent studio", slug: "concurrent-#{operator.id}"}
    branch = %{name: "Main", time_zone: "Europe/Moscow"}

    assert [{:ok, first}, {:ok, second}] =
             concurrent(fn ->
               Organizations.create(operator.id, "concurrent-key", attrs, branch)
             end)

    assert first.id == second.id

    invitation =
      unboxed(fn ->
        assert {:ok, invitation} = Identity.invite(operator.id, first.id, recipient.id, :owner)
        invitation
      end)

    results = concurrent(fn -> Identity.accept_invitation(recipient.id, invitation.token) end)
    assert Enum.count(results, &match?({:ok, %{role: :owner}}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :invalid_invitation})) == 1

    unboxed(fn ->
      assert {:ok, [_]} = Identity.list_memberships(recipient.id, first.id)
      assert {:ok, [%{default: true}]} = Organizations.list_branches(recipient.id, first.id)
    end)
  end

  test "two owner tabs finish the same Master profile in independent transactions" do
    alias Ritmica.Organizations.OwnerSetup

    {operator, org, owner} =
      unboxed(fn ->
        op = operator()

        {:ok, org} =
          OwnerSetup.provision(
            op.id,
            "owner-race",
            %{
              "mode" => "master",
              "name" => "Owner race",
              "email" => "race-#{op.id}@example.test"
            },
            "Initial-owner-race"
          )

        owner = Repo.get!(OwnerSetup, org).setup_owner_id
        {op.id, org, owner}
      end)

    on_exit(fn ->
      unboxed(fn ->
        Repo.delete_all(from(c in Ritmica.Workplace.Credential, where: c.account_id == ^owner))
        clean_up(operator, owner)
      end)
    end)

    results =
      run_concurrently(
        for name <- ["First", "Second"],
            do: fn ->
              OwnerSetup.finish(owner, org, 2, %{"name" => name, "owner_kind" => "individual"})
            end
      )

    assert [{:ok, %{setup_revision: 3}}] = Enum.filter(results, &match?({:ok, _}, &1))
    assert {:error, :idempotency_conflict} in results

    unboxed(fn ->
      assert {:ok, [_]} = Organizations.list_branches(owner, org)

      assert Repo.aggregate(Ritmica.Catalog.Performer, :count,
               prefix: OrganizationStorage.studio_prefix(org)
             ) == 1
    end)
  end

  test "competing organizations cannot confirm the same permanent address" do
    {operator, recipient} = unboxed(fn -> {operator(), account()} end)
    on_exit(fn -> unboxed(fn -> clean_up(operator.id, recipient.id) end) end)
    host = "same-label-#{operator.id}"
    branch = %{name: "Main", time_zone: "Europe/Moscow"}

    results =
      [1, 2]
      |> Enum.map(fn offset ->
        fn ->
          slug = "race-#{operator.id}-#{offset}"

          Organizations.create(
            operator.id,
            slug,
            %{name: slug, slug: slug, subdomain: host},
            branch
          )
        end
      end)
      |> run_concurrently()

    assert [{:ok, org}] = Enum.filter(results, &match?({:ok, _}, &1))
    assert {:error, :address_unavailable} in results

    unboxed(fn ->
      assert {:ok, [%{id: org_id}]} = Organizations.list_for_operator(operator.id)
      assert org_id == org.id
      assert %{permanent: true} = SiteAddresses.permanent(org_id)
    end)
  end

  # Each task checks out a real connection without a surrounding sandbox
  # transaction. The two commands are free to contend on PostgreSQL locks.
  defp concurrent(command), do: run_concurrently([command, command])

  defp run_concurrently(commands) do
    caller = self()

    tasks =
      for command <- commands do
        Task.async(fn ->
          unboxed(fn ->
            send(caller, {:connected, self()})
            assert_receive :go, 5_000
            command.()
          end)
        end)
      end

    for %{pid: pid} <- tasks, do: assert_receive({:connected, ^pid}, 5_000)
    Enum.each(tasks, &send(&1.pid, :go))
    Task.await_many(tasks)
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp clean_up(operator_id, recipient_id) do
    ids = Repo.all(from(o in Organization, where: o.created_by_id == ^operator_id, select: o.id))

    for table <-
          ~w(invitation_branches membership_branches invitations memberships branches) do
      Repo.delete_all(from(row in table, where: row.organization_id in ^ids))
    end

    # Release permanent addresses only when removing synthetic test rows.
    Repo.transaction(fn ->
      addresses = Repo.all(from(a in SiteAddresses.Address, where: a.organization_id in ^ids))
      job_ids = Enum.map(addresses, & &1.check_job_id)
      Repo.delete_all(from(j in Oban.Job, where: j.id in ^job_ids))
      Repo.query!("ALTER TABLE public.site_addresses DISABLE TRIGGER protect_permanent_address")
      Repo.delete_all(from(a in SiteAddresses.Address, where: a.organization_id in ^ids))
      Repo.query!("ALTER TABLE public.site_addresses ENABLE TRIGGER protect_permanent_address")
    end)

    Repo.delete_all(
      from(r in "organization_routes", prefix: "platform", where: r.organization_id in ^ids)
    )

    for org <- ids do
      prefix = OrganizationStorage.studio_prefix(org)
      Repo.query!("DROP SCHEMA IF EXISTS #{prefix} CASCADE", [], log: false)
    end

    Repo.delete_all(from(o in Organization, where: o.id in ^ids))
    Repo.delete_all(from(e in Ritmica.Audit, where: e.organization_id in ^ids))

    Repo.delete_all(
      from(a in Ritmica.Identity.Account, where: a.id in ^[operator_id, recipient_id])
    )
  end
end
