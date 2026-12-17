defmodule Ritmica.BranchPanelTest do
  use Ritmica.DataCase, async: true
  alias Ritmica.BranchPanel

  @defaults ~w(journal services clients schedule overview)

  test "favorites and mode persist independently; removing every favorite keeps the list empty" do
    %{owner: owner, org: org, branch: branch} = business(operator(), "panel-defaults")
    read = fn -> BranchPanel.read(owner.id, org.id, branch.id, @defaults) end
    update = fn action -> BranchPanel.update(owner.id, org.id, branch.id, @defaults, action) end
    assert %{enabled: false, favorites: @defaults} = read.()
    assert {:ok, %{enabled: true, favorites: @defaults}} = update.({:enable, true})

    for key <- @defaults, do: assert({:ok, _} = update.({:favorite, key, false}))
    assert %{enabled: true, favorites: []} = read.()
    assert {:ok, %{favorites: ["reports"]}} = update.({:favorite, "reports", true})
    assert {:ok, %{favorites: ["reports"]}} = update.({:favorite, "reports", true})
    assert {:ok, %{favorites: ["reports"], enabled: false}} = update.({:enable, false})
    assert %{enabled: false, favorites: ["reports"]} = read.()
  end

  test "settings belong to one account and one authorized branch" do
    s = business(operator(), "panel-scope")
    second = add_branch(s)
    manager = account("Manager")
    grant(s.owner, s.org, manager, :admin, [s.branch])

    assert {:ok, _} =
             BranchPanel.update(
               s.owner.id,
               s.org.id,
               s.branch.id,
               @defaults,
               {:favorite, "journal", false}
             )

    assert %{favorites: @defaults} =
             BranchPanel.read(manager.id, s.org.id, s.branch.id, @defaults)

    assert %{favorites: @defaults} = BranchPanel.read(s.owner.id, s.org.id, second.id, @defaults)

    assert {:error, _} =
             BranchPanel.update(manager.id, s.org.id, second.id, @defaults, {:enable, true})

    assert %{enabled: false, favorites: []} =
             BranchPanel.read(manager.id, s.org.id, second.id, @defaults)
  end
end
