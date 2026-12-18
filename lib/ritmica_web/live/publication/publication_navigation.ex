defmodule RitmicaWeb.PublicationNavigation do
  @moduledoc false

  def enabled?(%{role: _} = member),
    do:
      :online_booking in member.enabled_blocks and
        Ritmica.Permissions.available?(member, :publication)

  def enabled?(%{enabled_blocks: blocks}), do: :online_booking in blocks
  def enabled?(_), do: false

  def path(org, branch \\ nil) do
    path = "/panel/companies/#{org}/online-booking"
    if branch, do: path <> "?branch=#{branch}", else: path
  end
end
