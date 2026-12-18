defmodule Ritmica.Reports.LayoutOptions do
  @moduledoc "Selectable widgets and reset values shared by validation and layout editors."
  @widgets ~w(metrics statuses shortcuts branches)
  @shortcuts ~w(records customers team analytics)
  @default %{
    widgets: @widgets,
    shortcuts: ~w(records customers analytics),
    compact_widgets: ~w(statuses shortcuts)
  }

  def default, do: @default
  def catalog(:widgets), do: @widgets
  def catalog(:shortcuts), do: @shortcuts
  def catalog(:branch), do: ~w(metrics visits groups waitlist)
  def available_branch_widgets(available), do: Enum.filter(catalog(:branch), &(&1 in available))
end
