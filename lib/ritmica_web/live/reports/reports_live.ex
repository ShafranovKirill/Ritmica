defmodule RitmicaWeb.ReportsLive do
  @moduledoc false

  use Phoenix.LiveView, log: false

  import RitmicaWeb.ReportWorkspace, except: [sections: 1, path: 3, path: 4]
  alias RitmicaWeb.{AdminFields, ReportWorkspace}

  alias Ritmica.Reports

  @statuses [
    confirmed: "Подтверждённые",
    completed: "Завершённые",
    no_show: "Неявки",
    cancelled: "Отменённые"
  ]
  defdelegate sections(organization), to: ReportWorkspace
  defdelegate path(org, section, branch, params \\ %{}), to: ReportWorkspace

  @impl true
  def mount(_, _, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _, socket) do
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
      case data.section do
        :branch_report -> Reports.branch(actor, org.id, branch.id, start, stop)
        :network_report -> Reports.network(actor, org.id, start, stop, selected_ids(data, params))
      end
    end
  end

  defp command("filters", params, socket, context), do: filters(params, socket, context)
  defp command(_, _, socket, _), do: socket

  defp statuses, do: @statuses

  attr(:title, :string, required: true)
  attr(:value, :any, required: true)
  attr(:hint, :string, default: nil)

  defp metric(assigns) do
    ~H"""
    <section class="work-card admin-card report-metric">
      <h3>{@title}</h3>
      <strong>{@value}</strong>
      <small :if={@hint} class="work-hint">{@hint}</small>
    </section>
    """
  end

  defp total_visits(report), do: Enum.sum(Map.values(report.visits))

  defp percent(nil), do: "Нет данных"

  defp percent(ratio) do
    ratio
    |> Decimal.mult(100)
    |> Decimal.round(1)
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
    |> String.replace(".", ",")
    |> Kernel.<>(" %")
  end

  defp net(revenue) when map_size(revenue) == 0, do: "Нет данных"

  defp net(revenue) do
    revenue
    |> Enum.sort()
    |> Enum.map_join(" · ", fn {currency, row} -> money(row.net_minor, currency) end)
  end

  defp label_branch(data, id), do: Enum.find_value(data.branches, &(&1.id == id && &1.name))
end
