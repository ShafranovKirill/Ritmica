defmodule RitmicaWeb.PublicationNavigation do
  @moduledoc false

  def enabled?(%{role: _} = member),
    do:
      :online_booking in member.enabled_blocks and
        Ritmica.Permissions.available?(member, :publication)

  def enabled?(%{enabled_blocks: blocks}), do: :online_booking in blocks
  def enabled?(_), do: false

  def path(org, branch \\ nil, params \\ %{}),
    do: with_query("/panel/companies/#{org}/online-booking", branch, params)

  def release_path(org, branch, form),
    do: with_query("/panel/companies/#{org}/online-booking/release", branch, %{form: form})

  def workspace_branch(branches, branch_id, page) do
    case {branch_id, page && page.content["branch_ids"]} do
      {nil, [only]} -> Enum.find(branches, &(&1.id == only))
      {nil, _} -> List.first(branches)
      {requested, _} -> Enum.find(branches, &(&1.id == requested))
    end
  end

  defp with_query(base, branch, params) do
    params = Map.reject(params, fn {_, value} -> is_nil(value) end)
    params = if branch, do: Map.put(params, :branch, branch), else: params
    if params == %{}, do: base, else: base <> "?" <> URI.encode_query(params)
  end
end
