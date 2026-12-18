defmodule RitmicaWeb.StudioPaths do
  @moduledoc false
  def path(org, section, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    suffix =
      case section do
        :settings_index -> ""
        "branches" -> "/locations"
        _ -> "/#{section}"
      end

    "/panel/companies/#{org}/settings#{suffix}" <>
      if(map_size(query) > 0, do: "?" <> URI.encode_query(query), else: "")
  end
end
