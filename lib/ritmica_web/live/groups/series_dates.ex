defmodule RitmicaWeb.GroupsLive.SeriesDates do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.GroupsLive.Workspace, only: [local: 3]

  embed_templates("series_dates.html")

  attr(:data, :map, required: true)
  attr(:details, :map, required: true)
  attr(:focus_session, :integer, default: nil)
  attr(:drawer_base, :string, required: true)
  attr(:params, :map, required: true)
  attr(:section_params, :map, default: %{})
  attr(:filter, :string, default: nil)

  def list(assigns) do
    filter = if assigns.filter in ["upcoming", "available"], do: assigns.filter, else: "all"

    assigns
    |> assign(filter: filter, dates: select_dates(assigns.details.dates, filter))
    |> series_dates()
  end

  defp select_dates(dates, "all"), do: dates

  defp select_dates(dates, filter) do
    now = DateTime.utc_now()

    Enum.filter(dates, fn %{session: session, seats: seats} ->
      is_nil(session.cancelled_at) && DateTime.after?(session.starts_at, now) &&
        (filter == "upcoming" ||
           (is_nil(session.attendance_closed_at) && seats < session.capacity))
    end)
  end

  defp filter_path(data, id, params, filter) do
    params = if filter == "all", do: params, else: Map.put(params, "series_filter", filter)
    RitmicaWeb.GroupNavigation.series_path(data, id, params)
  end
end
