Code.require_file("policy.exs", __DIR__)
Code.require_file("snapshot.exs", __DIR__)
ExUnit.start()

defmodule BoundarySnapshotTest do
  use ExUnit.Case

  test "separates permissions, schema mappings and forbidden calls" do
    policy = BoundaryPolicy.load()
    before = BoundarySnapshot.rows(policy, [~w(Visits Example visits get/1)], [])
    edge = {"Ritmica.Scheduling", "Ritmica.PublicBooking", "availability/2"}
    after_rows = BoundarySnapshot.rows(policy, [~w(Public Example visits get/1,get/2)], [edge])
    assert "export Example.get/2" in (after_rows -- before)
    assert "table visits Visits Example" in (before -- after_rows)
    assert "table visits Public Example" in (after_rows -- before)

    assert "call Ritmica.Scheduling -> Ritmica.PublicBooking.availability/2 forbidden" in after_rows

    assert ["Forbidden:" <> _] = BoundaryPolicy.check(policy, Map.keys(policy.modules), [edge])
  end
end
