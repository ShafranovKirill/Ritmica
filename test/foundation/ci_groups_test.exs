defmodule Ritmica.CIGroupsTest do
  use ExUnit.Case, async: true
  alias Ritmica.CIGroups

  @files for group <-
               ~w(foundation workplace catalog scheduling shifts channels payments growth browser),
             do: "test/#{group}/example_test.exs"

  test "nested files appear exactly once, in a stable order" do
    files = ["test/catalog/a/nested_test.exs" | @files]
    groups = CIGroups.assign!(files)

    assert groups["catalog"] == [
             "test/catalog/a/nested_test.exs",
             "test/catalog/example_test.exs"
           ]

    assert groups |> Map.values() |> List.flatten() |> Enum.sort() == Enum.sort(files)
    assert groups == CIGroups.assign!(Enum.reverse(files))
  end

  test "missing suites, duplicates and unknown directories stop planning" do
    assert_raise ArgumentError, ~r/No test files/, fn -> CIGroups.assign!([]) end

    assert_raise ArgumentError, ~r/Empty groups: foundation/, fn ->
      CIGroups.assign!(tl(@files))
    end

    assert_raise ArgumentError, ~r/Duplicate/, fn -> CIGroups.assign!(@files ++ @files) end

    for file <- ["test/root_test.exs", "test/catalog_extra/new_test.exs"] do
      assert_raise ArgumentError, ~r/Unassigned/, fn -> CIGroups.assign!([file | @files]) end
    end
  end
end
