defmodule Ritmica.OrganizationStorageTest do
  use Ritmica.DataCase, async: false

  import Ecto.Query

  alias Ritmica.{OrganizationSchema, OrganizationStorage, Organizations}
  alias Ritmica.Identity.Membership
  alias Ritmica.Organizations.Branch

  defmodule BranchWithOrganization do
    use Ecto.Schema

    schema "branches" do
      belongs_to(:organization, Ritmica.Organizations.Organization)
    end
  end

  test "branch entry point preserves legacy storage and isolates identical local IDs" do
    operator = operator()
    first = business(operator, "storage-one")
    second = business(operator, "storage-two")

    assert {:ok, [%{name: "Main"}]} = Organizations.list_branches(first.owner.id, first.org.id)
    assert {:ok, %{id: 1}} = provision(first, "North")
    assert {:ok, %{id: 1}} = provision(second, "South")

    assert {:ok, [%{id: 1, name: "North"}]} =
             Organizations.list_branches(first.owner.id, first.org.id)

    assert {:ok, [%{id: 1, name: "South"}]} =
             Organizations.list_branches(second.owner.id, second.org.id)

    assert {:error, :forbidden} = Organizations.list_branches(first.owner.id, second.org.id)
    assert {:error, :organization_required} = Organizations.list_branches(first.owner.id, nil)

    assert {:ok, member_id} =
             OrganizationStorage.for_account(first.owner.id, first.org.id, :member, fn context,
                                                                                       member ->
               shared = OrganizationStorage.shared_prefix()

               branch =
                 from(b in BranchWithOrganization,
                   join: m in Membership,
                   prefix: ^shared,
                   on: m.organization_id == b.organization_id and m.id == ^member.id
                 )
                 |> then(&OrganizationStorage.scope(context, &1))
                 |> Repo.one!()
                 |> Repo.preload(:organization, prefix: shared)

               assert branch.organization.id == first.org.id

               assert %{rows: [["North"]]} =
                        Repo.query!(
                          "SELECT name FROM #{OrganizationStorage.prefix(context)}.branches WHERE id = $1",
                          [1]
                        )

               {:ok, member.id}
             end)

    assert is_integer(member_id)
  end

  test "database rejects a foreign membership and the same connection can query another studio after an error" do
    operator = operator()
    first = business(operator, "storage-east")
    second = business(operator, "storage-west")
    assert {:ok, _} = provision(first, "East")
    assert {:ok, _} = provision(second, "West")

    foreign =
      Repo.get_by!(Membership, organization_id: second.org.id, account_id: second.owner.id)

    prefix = OrganizationStorage.studio_prefix(first.org.id)
    connection = backend_pid()

    assert {:error, %{postgres: %{code: :foreign_key_violation}}} =
             Repo.transaction(
               fn ->
                 {:error, error} =
                   Repo.query(
                     "INSERT INTO #{prefix}.membership_branches (organization_id, membership_id, branch_id) VALUES ($1, $2, 1)",
                     [first.org.id, foreign.id],
                     mode: :savepoint
                   )

                 Repo.rollback(error)
               end,
               mode: :savepoint
             )

    assert backend_pid() == connection
    assert {:ok, [%{name: "West"}]} = Organizations.list_branches(second.owner.id, second.org.id)
    assert {:ok, [%{name: "East"}]} = Organizations.list_branches(first.owner.id, first.org.id)

    set_route(first.org.id, state: "paused")

    assert {:error, :organization_paused} =
             Organizations.list_branches(first.owner.id, first.org.id)
  end

  test "runtime database role receives data privileges without owning the studio schema" do
    studio = business(operator(), "storage-role")
    Repo.query!("CREATE ROLE ritmica_storage_test_app NOLOGIN")

    assert {:ok, 1} =
             OrganizationSchema.create(studio.org.id,
               application_role: "ritmica_storage_test_app"
             )

    prefix = OrganizationStorage.studio_prefix(studio.org.id)

    assert %{rows: [[true, false, true, false]]} =
             Repo.query!(
               """
               SELECT has_schema_privilege($1, $2, 'USAGE'),
                      has_schema_privilege($1, $2, 'CREATE'),
                      has_table_privilege($1, $2 || '.branches', 'INSERT'),
                      has_table_privilege($1, $2 || '.schema_migrations', 'UPDATE')
               """,
               ["ritmica_storage_test_app", prefix]
             )
  end

  defp provision(studio, name) do
    assert {:ok, 1} = OrganizationSchema.create(studio.org.id)
    set_route(studio.org.id, source: "studio")

    OrganizationStorage.for_organization(studio.org.id, fn context ->
      Ecto.Multi.new()
      |> Ecto.Multi.insert(
        :branch,
        %Branch{organization_id: studio.org.id, name: name, time_zone: "Europe/Moscow"},
        prefix: OrganizationStorage.prefix(context)
      )
      |> Repo.transact()
      |> then(fn {:ok, %{branch: branch}} -> {:ok, branch} end)
    end)
  end

  defp set_route(organization_id, changes) do
    Repo.update_all(
      from(r in "organization_routes",
        prefix: "platform",
        where: r.organization_id == ^organization_id
      ),
      set: changes
    )
  end

  defp backend_pid do
    %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
    pid
  end
end
