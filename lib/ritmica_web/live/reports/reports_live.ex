defmodule RitmicaWeb.ReportsLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  use Phoenix.LiveView, log: false

  import RitmicaWeb.ReportWorkspace
  import RitmicaWeb.ReportNavigation, only: [navigation_params: 3]
  alias RitmicaWeb.{AdminFields, ReportWorkspace}

  alias RitmicaWeb.AnalyticsComponents

  defp localized_statuses(),
    do: [
      confirmed: gettext("Подтверждённые"),
      completed: gettext("Завершённые"),
      no_show: gettext("Неявки"),
      cancelled: gettext("Отменённые")
    ]

  defdelegate sections(organization), to: RitmicaWeb.ReportNavigation
  defdelegate path(org, section, branch, params \\ %{}), to: RitmicaWeb.ReportNavigation

  @impl true
  def mount(_, _, socket), do: {:ok, assign(socket, :day_timer, nil)}

  @impl true
  def handle_params(params, _, socket) do
    params =
      case socket.assigns.live_action do
        :network_overview ->
          Map.put(params, "section", "network_report")

        action when action in [:network_analytics, :staff_analytics] ->
          Map.put(params, "section", Atom.to_string(action))

        _ ->
          params
      end

    params =
      if params["section"] == "network_report",
        do: Map.take(params, ~w(org section branch location)),
        else: params

    {:noreply, socket |> assign(params: params) |> refresh_screen()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket),
    do: {:noreply, refresh_screen(socket)}

  def handle_info({:timeout, timer, :refresh_today}, %{assigns: %{day_timer: timer}} = socket),
    do: {:noreply, refresh_screen(socket)}

  def handle_info({:timeout, _, :refresh_today}, socket), do: {:noreply, socket}

  defp refresh_screen(socket) do
    if socket.assigns.day_timer, do: Process.cancel_timer(socket.assigns.day_timer)
    socket = socket |> reset() |> refresh(&load/3)
    assign(socket, :day_timer, day_timer(socket))
  end

  defp day_timer(
         %{assigns: %{data: %{section: :network_report, content: %{branches: rows}}}} = socket
       ) do
    if connected?(socket) && rows != [] do
      next_day =
        rows
        |> Enum.map(fn row ->
          Ritmica.Organizations.BranchTime.bounds(row.day, row) |> elem(1)
        end)
        |> Enum.min(DateTime)

      delay = max(DateTime.diff(next_day, DateTime.utc_now(), :millisecond) + 1, 1)
      :erlang.start_timer(min(delay, :timer.minutes(1)), self(), :refresh_today)
    end
  end

  defp day_timer(_), do: nil

  @impl true
  def handle_event(event, params, socket),
    do: {:noreply, ReportWorkspace.event(socket, event, params, &load/3, &command/4, &reset/1)}

  defp reset(socket), do: assign(socket, draft: %{}, error: nil)

  defp load(actor, context, params), do: ReportWorkspace.load(actor, context, params, &content/3)

  defp content(actor, %{section: :network_report, org: org}, params) do
    with {:ok, result} <- Ritmica.Reports.today(actor, org.id) do
      case params["location"] do
        value when value in [nil, ""] ->
          {:ok, result}

        raw ->
          case Enum.find(result.branches, &(&1.branch_id == AdminFields.id(raw))) do
            nil -> {:error, :not_found}
            row -> {:ok, %{branches: [row], totals: Ritmica.Reports.totals([row])}}
          end
      end
    end
  end

  defp content(actor, %{section: :personal_stats} = data, _) do
    with {:ok, start, stop} <- dates(data.filters) do
      Ritmica.Reports.personal_report(
        actor,
        data.org.id,
        data.branch && data.branch.id,
        start,
        stop
      )
    end
  end

  defp content(actor, %{section: :staff_analytics} = data, params) do
    performer = params["performer"]
    performer = if performer in [nil, ""], do: nil, else: AdminFields.id(performer) || :invalid

    with {:ok, start, stop} <- dates(data.filters) do
      Ritmica.Reports.staff_report(
        actor,
        data.org.id,
        selected_ids(data, params),
        start,
        stop,
        performer
      )
    end
  end

  defp content(actor, data, params) do
    %{org: org, branch: branch} = data

    with {:ok, start, stop} <- dates(data.filters) do
      scope =
        case data.section do
          :branch_report ->
            {:branch, branch.id}

          :network_analytics ->
            {:network, selected_ids(data, params)}
        end

      filters = Map.put(AnalyticsComponents.filters(params), :compact, compact?(data, params))
      Ritmica.Reports.analytics(actor, org.id, scope, start, stop, filters)
    end
  end

  defp command(
         "today-filter",
         %{"location" => location},
         socket,
         %{section: :network_report} = data
       )
       when is_binary(location) do
    query = if location == "", do: %{}, else: %{"location" => location}
    source = RitmicaWeb.NetworkWorkspace.return_context(data.branch, socket.assigns.params)

    push_patch(socket,
      to: RitmicaWeb.NetworkWorkspace.path(data.org.id, :overview, source, query)
    )
  end

  defp command(_, _, socket, %{section: :network_report}), do: socket

  defp command("filters", params, socket, context), do: filters(params, socket, context)

  defp command(
         "report-order",
         %{"sort" => sort} = submitted,
         %{assigns: %{data: data, params: current}} = socket,
         _
       )
       when sort in ["", "newest"] do
    options =
      Map.merge(
        Map.take(current, ~w(course trainer status source)),
        Map.take(submitted, ~w(status source sort))
      )

    push_patch(socket, to: AnalyticsComponents.link(data, current, options))
  end

  defp command("group-filters", params, %{assigns: %{data: data, params: current}} = socket, _) do
    query =
      Map.merge(AnalyticsComponents.query(data, current), Map.take(params, ~w(course trainer)))

    push_patch(socket, to: target(data, query))
  end

  defp command(_, _, socket, _), do: socket

  defp statuses, do: localized_statuses()

  defp compact?(data, params),
    do: data.section == :network_report and !Map.has_key?(params, "series")

  import AnalyticsComponents, only: [total_visits: 1, percent: 1, net: 1]

  defp label_branch(data, id), do: Enum.find_value(data.branches, &(&1.id == id && &1.name))

  defp branch_report_link(%{section: :network_analytics} = data, branch_id),
    do: target(data, Map.put(period_link(data), "branches", [branch_id]))

  defp branch_report_link(data, branch_id),
    do: path(data.org.id, :branch_report, branch_id, period_link(data))

  defp staff_report(assigns) do
    ~H"""
    <SaladUI.Card.card id="report-staff" class="work-card admin-card admin-stack">
      <div class="report-heading">
        <h2>{gettext("Показатели сотрудников по локациям")}</h2>
      </div>
      <RitmicaWeb.WorkplaceControls.empty_state :if={@data.content.rows == []}>{gettext("Нет сотрудников по выбранным фильтрам.")}</RitmicaWeb.WorkplaceControls.empty_state>
      <div :if={@data.content.rows != []} class="report-table" tabindex="0" role="region" aria-label={gettext("Показатели сотрудников по локациям")}>
        <.live_component :let={page_rows} module={RitmicaWeb.TableCollection} id="staff-report-rows" rows={@data.content.rows}
          orders={[{"name", gettext("По имени"), &String.downcase(&1.name)}, {"visits", gettext("Больше визитов"), &(-total_visits(&1))}]}>
          <RitmicaWeb.DataTable.table>
            <SaladUI.Table.table_header>
              <SaladUI.Table.table_row>
                <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Сотрудник")}</SaladUI.Table.table_head>
                <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Локация")}</SaladUI.Table.table_head>
                <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Визиты")}</SaladUI.Table.table_head>
                <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Завершённые")}</SaladUI.Table.table_head>
                <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Неявки")}</SaladUI.Table.table_head>
                <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Отмены")}</SaladUI.Table.table_head>
                <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Выручка")}</SaladUI.Table.table_head>
              </SaladUI.Table.table_row>
            </SaladUI.Table.table_header>
            <SaladUI.Table.table_body>
              <SaladUI.Table.table_row :for={row <- page_rows} id={"report-performer-#{row.performer_id}-#{row.branch_id}"}>
                <SaladUI.Table.table_head {%{scope: "row"}}><RitmicaWeb.TableLinks.entity kind={:staff} org={@data.org} branch={row.branch_id} id={row.performer_id} label={row.name} /></SaladUI.Table.table_head>
                <SaladUI.Table.table_cell data-label={gettext("Локация")}><RitmicaWeb.TableLinks.entity kind={:branch} org={@data.org} branch={row.branch_id} label={label_branch(@data, row.branch_id)} /></SaladUI.Table.table_cell>
                <SaladUI.Table.table_cell data-label={gettext("Визиты")}>{total_visits(row)}</SaladUI.Table.table_cell>
                <SaladUI.Table.table_cell data-label={gettext("Завершённые")}>{Map.get(row.visits, :completed, 0)}</SaladUI.Table.table_cell>
                <SaladUI.Table.table_cell data-label={gettext("Неявки")}>{Map.get(row.visits, :no_show, 0)}</SaladUI.Table.table_cell>
                <SaladUI.Table.table_cell data-label={gettext("Отмены")}>{Map.get(row.visits, :cancelled, 0)}</SaladUI.Table.table_cell>
                <SaladUI.Table.table_cell data-label={gettext("Выручка")}>{net(row.revenue)}</SaladUI.Table.table_cell>
              </SaladUI.Table.table_row>
            </SaladUI.Table.table_body>
          </RitmicaWeb.DataTable.table>
        </.live_component>
      </div>
    </SaladUI.Card.card>
    """
  end
end
