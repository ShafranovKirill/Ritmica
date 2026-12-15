defmodule RitmicaWeb.GroupsLive.SeriesDates do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.GroupsLive.Workspace, only: [local: 3]
  alias RitmicaWeb.GroupsLive

  embed_templates("series_dates.html")

  attr(:data, :map, required: true)
  attr(:details, :map, required: true)
  attr(:focus_session, :integer, default: nil)
  def list(assigns), do: series_dates(assigns)
end
