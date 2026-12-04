defmodule RitmicaWeb.GroupsLive.SeriesDates do
  @moduledoc false
  use Phoenix.Component

  import RitmicaWeb.GroupsLive.Workspace, only: [local: 2]
  alias RitmicaWeb.GroupsLive

  embed_templates("series_dates.html")

  attr(:data, :map, required: true)
  def list(assigns), do: series_dates(assigns)
end
