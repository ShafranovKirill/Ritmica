defmodule Ritmica.ModuleContractsTest do
  use ExUnit.Case, async: true
  alias RitmicaWeb.WorkplaceLive.JournalFilters
  alias RitmicaWeb.JournalPaths
  alias RitmicaWeb.StudioLive.CatalogSection.CatalogForm

  test "calendar context survives both directions of visit navigation" do
    params = %{
      "day" => "2026-12-24",
      "view" => "week",
      "staff" => "5,8",
      "spaces" => "1,2",
      "grouping" => "spaces",
      "color" => "space",
      "status" => "arrived",
      "service" => "4",
      "scale" => "10"
    }

    assert {:ok, filters} = JournalFilters.journal_filters(params, false)

    context =
      JournalFilters.journal_params(%{
        day: ~D[2026-12-24],
        view: "week",
        filters: filters,
        params: params
      })

    for path <- [JournalPaths.visit_path(1, 2, context), JournalPaths.journal_path(1, 3, context)] do
      assert URI.decode_query(URI.parse(path).query) == params
    end

    assert {:error, :forbidden} =
             JournalFilters.journal_filters(%{"payment_status" => "paid"}, false)
  end

  test "legacy single location and hidden blanks are supported, malformed ids cannot broaden scope" do
    assert CatalogForm.form_ids(%{}) == []
    assert CatalogForm.form_ids(%{"locations" => "42"}) == [42]

    assert CatalogForm.form_ids(%{"locations" => ["", "42", "bad", %{}, "0"]}) == [
             42,
             nil,
             nil,
             nil
           ]
  end
end
