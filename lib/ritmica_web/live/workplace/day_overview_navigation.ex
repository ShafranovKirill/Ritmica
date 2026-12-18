defmodule RitmicaWeb.DayOverviewNavigation do
  @moduledoc false

  def available?(%{role: role}), do: role in [:owner, :admin]
  def available?(_), do: false

  def path(org, branch), do: "/panel/companies/#{org}/locations/#{branch}/day-overview"
end
