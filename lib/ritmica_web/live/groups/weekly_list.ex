defmodule RitmicaWeb.GroupsLive.WeeklyList do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component
  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]
  import RitmicaWeb.GroupsLive.Workspace, only: [local: 2]

  alias RitmicaWeb.GroupsLive

  embed_templates("weekly_list.html")

  attr(:data, :map, required: true)
  def list(assigns), do: weekly_list(assigns)
end
