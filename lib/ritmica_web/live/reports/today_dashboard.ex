defmodule RitmicaWeb.TodayDashboard do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{AnalyticsComponents, JournalPaths, NetworkWorkspace}

  attr(:data, :map, required: true)
  attr(:actor, :integer, required: true)

  def dashboard(assigns) do
    ~H"""
    <section id="today-dashboard" class="today-dashboard" aria-label={gettext("Сводка за сегодня")}>
      <div class="today-date"><.icon name="calendar-days" />{gettext("Сегодня")}
        <time :if={@data.content && length(Enum.uniq_by(@data.content.branches, & &1.day)) == 1}
          datetime={hd(@data.content.branches).day}>{Calendar.strftime(hd(@data.content.branches).day, "%d.%m.%Y")}</time>
      </div>
      <RitmicaWeb.WorkplaceControls.empty_state :if={@data.branches == []}>{gettext("Нет доступных локаций.")}</RitmicaWeb.WorkplaceControls.empty_state>
      <.live_component :if={@data.content && @data.branches != []} :let={layout}
        module={RitmicaWeb.DashboardLayoutEditor} id="today-layout" actor={@actor} org_id={@data.org.id}>
        <div class="today-sections">
          <div :for={widget <- layout.widgets} id={"today-#{widget}"} class={["today-widget", widget in layout.compact_widgets && "today-widget-half"]}>
            <.widget kind={widget} data={@data} shortcuts={layout.shortcuts} />
          </div>
        </div>
      </.live_component>
    </section>
    """
  end

  defp widget(%{kind: "metrics"} = assigns) do
    totals = assigns.data.content.totals

    metrics = [
      {gettext("Визиты"), AnalyticsComponents.total_visits(totals), "calendar-days"},
      {gettext("Завершённые"), Map.get(totals.visits, :completed, 0), "list-checks"},
      {gettext("Загрузка"), AnalyticsComponents.percent(totals.utilization), "clock"},
      {gettext("Выручка за визиты"), AnalyticsComponents.net(totals.revenue), "wallet"}
    ]

    assigns = assign(assigns, :metrics, metrics)

    ~H"""
    <dl class="today-metrics">
      <div :for={{label, value, icon} <- @metrics} class="today-metric">
        <dt><.icon name={icon} />{label}</dt><dd>{value}</dd>
      </div>
    </dl>
    """
  end

  defp widget(%{kind: "statuses"} = assigns) do
    counts = assigns.data.content.totals.visits

    rows =
      for {status, label} <- [
            confirmed: gettext("Подтверждённые"),
            completed: gettext("Завершённые"),
            cancelled: gettext("Отменённые"),
            no_show: gettext("Неявки")
          ] do
        {status, label, Map.get(counts, status, 0)}
      end

    assigns = assign(assigns, rows: rows, total: Enum.sum(Map.values(counts)))

    ~H"""
    <section class="today-card">
      <h2>{gettext("Визиты по статусам")}</h2>
      <RitmicaWeb.WorkplaceControls.empty_state :if={@total == 0}>{gettext("На сегодня записей нет.")}</RitmicaWeb.WorkplaceControls.empty_state>
      <div :if={@total > 0} class="today-status-track" aria-hidden="true">
        <span :for={{key, _, n} <- @rows} :if={n > 0} data-status={key} style={"flex-grow: #{n}"}></span>
      </div>
      <dl class="today-status-list"><div :for={{key, label, n} <- @rows}>
        <dt><i data-status={key}></i>{label}</dt><dd>{n}</dd>
      </div></dl>
    </section>
    """
  end

  defp widget(%{kind: "branches"} = assigns) do
    assigns =
      assign(assigns,
        names: Map.new(assigns.data.branches, &{&1.id, &1.name}),
        mixed_days?: length(Enum.uniq_by(assigns.data.content.branches, & &1.day)) > 1
      )

    ~H"""
    <section class="today-card">
      <h2>{gettext("По локациям")}</h2>
      <div class="report-table">
        <RitmicaWeb.DataTable.table id="report-network" class="today-table" aria-label={gettext("Показатели локаций")}>
          <thead><tr><th>{gettext("Локация")}</th><th>{gettext("Визиты")}</th><th>{gettext("Загрузка")}</th><th>{gettext("Выручка")}</th><th>{gettext("Ближайшая запись")}</th><th>{gettext("Расписание")}</th></tr></thead>
          <tbody><tr :for={row <- @data.content.branches}>
            <th scope="row">{@names[row.branch_id]}
              <time :if={@mixed_days?} class="today-branch-day" datetime={row.day}>{Calendar.strftime(row.day, "%d.%m.%Y")}</time>
            </th><td data-label={gettext("Визиты")}>{AnalyticsComponents.total_visits(row)}</td>
            <td data-label={gettext("Загрузка")}>{AnalyticsComponents.percent(row.utilization)}</td><td data-label={gettext("Выручка")}>{AnalyticsComponents.net(row.revenue)}</td>
            <td data-label={gettext("Ближайшая запись")}>
              <.link :if={row.next_visit && RitmicaWeb.TableLinks.journal?(@data.org, row.branch_id)} class="work-inline-link" navigate={JournalPaths.visit_path(@data.org.id, row.next_visit.id, %{})}>
                <time datetime={row.next_visit.starts_at}>{row.next_visit.starts_at |> DateTime.shift_zone!(row.time_zone) |> Calendar.strftime("%H:%M")}</time>
              </.link>
              <time :if={row.next_visit && !RitmicaWeb.TableLinks.journal?(@data.org, row.branch_id)}>{row.next_visit.starts_at |> DateTime.shift_zone!(row.time_zone) |> Calendar.strftime("%H:%M")}</time>
              <span :if={!row.next_visit}>{gettext("Нет записей впереди")}</span>
            </td>
            <td><RitmicaWeb.DataTable.action :if={RitmicaWeb.TableLinks.journal?(@data.org, row.branch_id)} navigate={JournalPaths.journal_path(@data.org.id, row.branch_id, %{"day" => Date.to_iso8601(row.day)})} aria-label={gettext("Журнал локации %{name}", name: @names[row.branch_id])} icon="calendar-days" label={gettext("Открыть")} /></td>
          </tr></tbody>
        </RitmicaWeb.DataTable.table>
      </div>
    </section>
    """
  end

  defp widget(%{kind: "shortcuts"} = assigns) do
    destinations = %{
      "records" => {:records, gettext("Записи"), "calendar-days"},
      "team" => {:team, gettext("Сотрудники"), "users-round"},
      "customers" => {:customers, gettext("Клиенты"), "book-user"},
      "analytics" => {:network_analytics, gettext("Аналитика"), "chart-no-axes-column-increasing"}
    }

    links =
      for id <- assigns.shortcuts,
          {section, label, icon} = destinations[id],
          Ritmica.Permissions.available?(
            assigns.data.org,
            %{
              records: :network_records,
              customers: :network_customers,
              team: :manage,
              network_analytics: :network_reports
            }[section]
          ) do
        {label, icon,
         NetworkWorkspace.path(
           assigns.data.org.id,
           section,
           assigns.data.branch && assigns.data.branch.id
         )}
      end

    assigns = assign(assigns, :links, links)

    ~H"""
    <section :if={@links != []} class="today-card">
      <h2>{gettext("Быстрые переходы")}</h2>
      <nav class="today-shortcuts" aria-label={gettext("Быстрые переходы")}>
        <RitmicaWeb.WorkplaceControls.action_link :for={{label, icon, path} <- @links} navigate={path} variant="outline">
          <.icon name={icon} />{label}
        </RitmicaWeb.WorkplaceControls.action_link>
      </nav>
    </section>
    """
  end

  defp icon(assigns) do
    ~H"""
    <svg class="today-icon" aria-hidden="true"><use href={"#ritmica-icon-" <> @name} /></svg>
    """
  end
end
