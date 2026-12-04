defmodule Ritmica.FoundationConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Ritmica.TestFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Ritmica.{Identity, Organizations, Repo}
  alias Ritmica.Organizations.Organization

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

  # Each task checks out a real connection without a surrounding sandbox
  # transaction. The two commands are free to contend on PostgreSQL locks.
  defp concurrent(command) do
    caller = self()

    tasks =
      for _ <- 1..2 do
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
          ~w(audit_events invitation_branches membership_branches invitations memberships branches) do
      Repo.delete_all(from(row in table, where: row.organization_id in ^ids))
    end

    Repo.delete_all(from(o in Organization, where: o.id in ^ids))

    Repo.delete_all(
      from(a in Ritmica.Identity.Account, where: a.id in ^[operator_id, recipient_id])
    )
  end
end
