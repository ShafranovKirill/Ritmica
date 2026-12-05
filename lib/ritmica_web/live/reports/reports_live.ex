defmodule RitmicaWeb.ReportsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  use Phoenix.LiveView, log: false

  import RitmicaWeb.ReportWorkspace, except: [sections: 1, path: 3, path: 4]
  alias RitmicaWeb.{AdminFields, ReportWorkspace}

  alias Ritmica.Reports.Analytics
  alias RitmicaWeb.AnalyticsComponents

  defp localized_statuses(),
    do: [
      confirmed: gettext("Подтверждённые"),
      completed: gettext("Завершённые"),
      no_show: gettext("Неявки"),
      cancelled: gettext("Отменённые")
    ]

  defdelegate sections(organization), to: ReportWorkspace
  defdelegate path(org, section, branch, params \\ %{}), to: ReportWorkspace

  @impl true
  def mount(_, _, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _, socket) do
    params =
      if socket.assigns.live_action == :network_overview,
        do: Map.put(params, "section", "network_report"),
        else: params

    {:noreply, socket |> assign(params: params) |> reset() |> refresh(&load/3)}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, socket |> reset() |> refresh(&load/3)}

  @impl true
  def handle_event(event, params, socket),
    do: {:noreply, ReportWorkspace.event(socket, event, params, &load/3, &command/4, &reset/1)}

  defp reset(socket), do: assign(socket, draft: %{}, error: nil)

  defp load(actor, context, params), do: ReportWorkspace.load(actor, context, params, &content/3)

  defp content(actor, data, params) do
    %{org: org, branch: branch} = data

    with {:ok, start, stop} <- dates(data.filters) do
      scope =
        case data.section do
          :branch_report -> {:branch, branch.id}
          :network_report -> {:network, selected_ids(data, params)}
        end

      Analytics.read(actor, org.id, scope, start, stop, AnalyticsComponents.filters(params))
    end
  end

  defp command("filters", params, socket, context), do: filters(params, socket, context)

  defp command("group-filters", params, %{assigns: %{data: data, params: current}} = socket, _) do
    query =
      Map.merge(AnalyticsComponents.query(data, current), Map.take(params, ~w(course trainer)))

    push_patch(socket, to: target(data, query))
  end

  defp command(_, _, socket, _), do: socket

  defp statuses, do: localized_statuses()

  import AnalyticsComponents, only: [total_visits: 1, percent: 1, net: 1]

  defp label_branch(data, id), do: Enum.find_value(data.branches, &(&1.id == id && &1.name))
end
