Code.require_file("../support/migration_case.exs", __DIR__)

defmodule Ritmica.SegmentRevisionTest do
  use Ritmica.MigrationCase, async: false
  import Ritmica.TestFixtures
  alias Ritmica.{CRM, Customers, Organizations, Repo}
  alias Ritmica.CRM.RelationDirectory

  @target 20_261_231_000_200
  @tag :database
  test "upgrade, reprovision and rollback retain old snapshots and distinguish live rules", %{
    migrations: migrations
  } do
    Ecto.Migrator.run(Repo, migrations, :up, to: @target - 1, log: false)
    business = provisioned_business("previous-segments")
    id = business.org.id
    prefixes = ["public", "org_#{id}"]

    for prefix <- prefixes do
      Repo.query!(
        "INSERT INTO #{prefix}.customer_segments(organization_id,name,criteria,calculated_at) VALUES ($1,'Live','{}',NULL),($1,'Saved','{}','2026-01-01')",
        [id]
      )
    end

    migration = Map.fetch!(Map.new(migrations), @target)
    assert :ok = Ecto.Migrator.up(Repo, @target, migration, log: false)

    revisions =
      for prefix <- prefixes do
        assert [[nil], [revision]] =
                 Repo.query!(
                   "SELECT snapshot_revision FROM #{prefix}.customer_segments WHERE organization_id=$1 ORDER BY name",
                   [id]
                 ).rows

        assert byte_size(revision) == 16
        Repo.query!("SELECT platform.install_segment_revisions($1)", [prefix])

        assert [[^revision]] =
                 Repo.query!(
                   "SELECT snapshot_revision FROM #{prefix}.customer_segments WHERE organization_id=$1 AND calculated_at IS NOT NULL",
                   [id]
                 ).rows

        revision
      end

    assert length(Enum.uniq(revisions)) == 2
    new = provisioned_business("new-segments")

    assert [] ==
             Repo.query!("SELECT snapshot_revision FROM org_#{new.org.id}.customer_segments").rows

    assert :ok = Ecto.Migrator.down(Repo, @target, migration, log: false)

    for prefix <- prefixes do
      assert [[2, 1]] ==
               Repo.query!(
                 "SELECT count(*),count(calculated_at) FROM #{prefix}.customer_segments WHERE organization_id=$1",
                 [id]
               ).rows
    end
  end

  @tag :database
  test "a reader waits for a concurrent replacement and observes its version and members together",
       %{migrations: migrations, repo: repo} do
    Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false)
    s = Ritmica.SchedulingFixtures.provisioned_studio("segment-race")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, segment} = CRM.create_segment(a, o, "Saved", "", %{"stage" => "new"}, true)
    {:ok, other} = Customers.create(a, o, s.branch.id, %{name: "New", phone: "+79980000003"})
    ctx = %{cursor_scope: %{actor: a, company: o, channel: :panel, permissions: :owner}}
    parent = self()

    {:ok, {task, revision}} =
      Repo.transact(fn ->
        {:ok, updated} = CRM.update_segment(a, o, segment.id, :refresh)

        task =
          Task.async(fn ->
            Repo.put_dynamic_repo(repo)

            Repo.checkout(fn ->
              [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
              send(parent, {:reader, pid})

              RelationDirectory.page(
                ctx,
                %{key: {:crm, :segment_customers}, scope: :company},
                {:segment, segment.id}
              )
            end)
          end)

        assert_receive {:reader, pid}, 5000

        assert Enum.any?(1..200, fn _ ->
                 case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows do
                   [[true]] ->
                     true

                   _ ->
                     Process.sleep(10)
                     false
                 end
               end)

        {:ok, {task, updated.snapshot_revision}}
      end)

    {:ok, page} = Task.await(task)
    refute revision == segment.snapshot_revision
    assert page.origin.revision == revision

    assert Enum.map(page.items, & &1.target) == [
             {:customer, s.customer.id},
             {:customer, other.id}
           ]
  end
end
