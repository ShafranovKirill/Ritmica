defmodule Ritmica.Catalog.SpacesConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Ritmica.TestFixtures

  import Ritmica.IndependentConnections
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Organizations, Repo, Spaces}

  test "two actors can archive both free spaces on independent connections" do
    {operator, studio, actor, rooms} =
      unboxed(fn ->
        operator = operator()
        studio = business(operator, "spaces-concurrency-#{operator.id}")
        actor = account("Other owner")
        grant(operator, studio.org, actor, :owner)

        assert {:ok, _} =
                 Organizations.update_branch(studio.owner.id, studio.org.id, studio.branch.id, %{
                   "spaces" => [%{"name" => "Second"}]
                 })

        assert {:ok, [_, _] = rows} =
                 Spaces.list_spaces(studio.owner.id, studio.org.id, studio.branch.id)

        {operator, studio, actor, rows}
      end)

    on_exit(fn -> unboxed(fn -> clean_up(operator, studio, actor) end) end)
    org = studio.org.id
    branch = studio.branch.id
    results = archive(studio, actor, rooms)
    assert [{:ok, _}, {:ok, _}] = results
    assert {:ok, []} = unboxed(fn -> Spaces.list_spaces(studio.owner.id, org, branch) end)
  end

  test "a live reservation blocks only its own archive on concurrent connections" do
    {studio, actor, rooms, visit} =
      unboxed(fn ->
        studio = studio("reserved-archive")
        actor = account("Other owner")
        grant(studio.operator, studio.org, actor, :owner)
        trainer = performer(studio)
        shift(studio, trainer)
        first = selection(studio, moment(studio, ~T[10:00:00]), trainer)

        {:ok, [visit]} =
          Ritmica.Bookings.book(studio.owner.id, studio.org.id, "reserve", studio.customer.id, [
            first
          ])

        {:ok, _} =
          Organizations.update_branch(studio.owner.id, studio.org.id, studio.branch.id, %{
            "spaces" => [%{"name" => "Free"}]
          })

        {:ok, rooms} = Spaces.list_spaces(studio.owner.id, studio.org.id, studio.branch.id)
        {studio, actor, rooms, Repo.get!(Ritmica.Scheduling.Booking, visit)}
      end)

    on_exit(fn -> unboxed(fn -> clean_up(studio.operator, studio, actor) end) end)
    results = archive(studio, actor, rooms)
    assert [{:error, {:space, 0, changes}}] = Enum.filter(results, &match?({:error, _}, &1))
    assert changes.errors[:name]
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1

    unboxed(fn ->
      assert {:ok, [room]} = Spaces.list_spaces(studio.owner.id, studio.org.id, studio.branch.id)
      assert room.id == visit.space_id
      assert Repo.reload!(visit) == visit
    end)
  end

  defp archive(studio, actor, rooms) do
    race(Enum.zip(rooms, [studio.owner, actor]), fn {room, account} ->
      Organizations.update_branch(account.id, studio.org.id, studio.branch.id, %{
        "spaces" => [%{"id" => room.id, "archived" => true}]
      })
    end)
  end

  defp clean_up(operator, studio, actor) do
    org = studio.org.id

    Repo.delete_all(
      from(j in Oban.Job,
        where:
          j.queue == "availability" and
            fragment("?->>'organization_id'", j.args) == ^to_string(org)
      )
    )

    for table <-
          ~w(booking_events booking_commands bookings performer_occupancies availability_days availability_scopes schedule_rules customers offerings service_branches services service_categories performer_branches performers audit_events invitation_branches membership_branches invitations memberships branches) do
      Repo.delete_all(from(row in table, where: row.organization_id == ^org))
    end

    Repo.delete_all(
      from(r in "organization_routes", prefix: "platform", where: r.organization_id == ^org)
    )

    Repo.delete!(studio.org)
    Enum.each([actor, studio.owner, operator], &Repo.delete!/1)
  end
end
