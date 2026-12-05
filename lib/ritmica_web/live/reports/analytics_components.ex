defmodule RitmicaWeb.AnalyticsComponents do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.ReportWorkspace, only: [target: 2, period_link: 1, money: 2]

  alias Ritmica.Reports
  alias Ritmica.Reports.Analytics
  alias RitmicaWeb.{FinanceLive, GroupsLive, JournalPaths, OperationsLive}

  defp localized_metrics(),
    do: [
      visits: gettext("Визиты"),
      cancelled: gettext("Отмены"),
      utilization: gettext("Загрузка"),
      revenue: gettext("Выручка")
    ]

  defp localized_details(),
    do:
      localized_metrics() ++
        [
          groups: gettext("Посещаемость групп"),
          audience: gettext("Новые и повторные клиенты"),
          renewals: gettext("Продления абонементов")
        ]

  defp localized_statuses(),
    do: [
      confirmed: gettext("Подтверждённые"),
      completed: gettext("Завершённые"),
      no_show: gettext("Неявки"),
      cancelled: gettext("Отменённые")
    ]

  defp localized_sources(),
    do: [
      staff: gettext("Сотрудник"),
      guest: gettext("Гостевая запись"),
      customer: gettext("Запись клиента")
    ]

  defp metrics, do: localized_metrics()
  defp sources, do: localized_sources()
  defp status_label(status), do: Keyword.get(localized_statuses(), status)
  defp source_label(source), do: Keyword.get(localized_sources(), source)

  def filters(params) do
    %{
      series: choice(localized_metrics(), params["series"]) || :visits,
      detail: choice(localized_details(), params["detail"]),
      status: choice(localized_statuses(), params["status"]),
      source: choice(localized_sources(), params["source"]),
      course: optional_id(params["course"]),
      trainer: optional_id(params["trainer"]),
      cursor: cursor(params["cursor"])
    }
  end

  defp choice(options, raw),
    do: Enum.find_value(options, fn {key, _} -> if to_string(key) == raw, do: key end)

  defp optional_id(raw) when raw in [nil, ""], do: nil
  defp optional_id(raw), do: id(raw) || :invalid

  defp cursor(raw) when is_binary(raw) and byte_size(raw) < 64 do
    with [at, key] <- String.split(raw, ",", parts: 2),
         {:ok, timestamp, _} <- DateTime.from_iso8601(at),
         id when is_integer(id) <- id(key) do
      {timestamp, id}
    else
      _ -> nil
    end
  end

  defp cursor(_), do: nil

  def query(data, params) do
    params
    |> Map.take(~w(branches series detail))
    |> Map.merge(period_link(data))
  end

  def link(data, params, options) do
    query =
      data
      |> query(params)
      |> Map.merge(options)
      |> Map.reject(fn {_, value} -> value in [nil, ""] end)

    target(data, query)
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:compact, :boolean, default: false)

  def overview(assigns) do
    %{totals: now, previous: before} = assigns.data.content
    assigns = assign(assigns, now: now, before: before, series: filters(assigns.params).series)

    ~H"""
    <p id="report-comparison-period" class="work-hint">
      {gettext("Сравнение с предыдущим периодом ·")} {period(
        @data.content.previous_days.first,
        @data.content.previous_days.last
      )}
    </p>
    <div class="report-metrics">
      <.card
        :for={{key, title} <- metrics()}
        title={title}
        value={value(@now, key)}
        patch={link(@data, @params, %{"detail" => key})}
      >
        <div :for={row <- comparison(@now, @before, key)}>
          <span>{row}</span>
        </div>
        <span :if={key == :utilization}>
          {@now.occupied_minutes} {gettext("из")} {@now.scheduled_minutes} {gettext("мин · ранее")} {@before.occupied_minutes} {gettext("из")} {@before.scheduled_minutes} {gettext("мин")}
        </span>
        <span :if={key == :utilization && is_nil(@now.utilization)}>
          {gettext("За выбранный период нет рассчитанных рабочих минут.")}
        </span>
        <span :if={key == :revenue}>
          {gettext("Оплаты за визиты, начавшиеся в выбранном периоде, за вычетом возвратов по ним.")}
        </span>
      </.card>
    </div>
    <.trend :if={!@compact} points={@data.content.points} series={@series} data={@data} params={@params} />
    <div :if={!@compact} class="report-extra-metrics">
      <% groups = @data.content.groups.summary %>
      <% audience = @data.content.audience %>
      <.card
        title={gettext("Заполняемость групп")}
        value={percent(Reports.ratio(groups.visits, groups.seats))}
        patch={link(@data, @params, %{"detail" => "groups"})}
      >
        {groups.visits} {gettext("из")} {groups.seats} {gettext("мест · ведомости закрыты для")} {groups.closed} {gettext("из")} {groups.completed} {gettext("занятий")}
      </.card>
      <.card
        title={gettext("Повторные посещения")}
        value={percent(audience_ratio(audience))}
        patch={link(@data, @params, %{"detail" => "audience"})}
      >
        {audience.returning.customers} {gettext("вернувшихся ·")} {audience.new.customers} {gettext("новых")}
      </.card>
      <.card
        :if={@data.content.renewals}
        title={gettext("Продления абонементов")}
        value={renewal_value(@data.content.renewals.summary)}
        patch={link(@data, @params, %{"detail" => "renewals"})}
      >
        {gettext("Выбранные филиалы · UTC")}<br />{renewal_counts(@data.content.renewals.summary)}
      </.card>
    </div>
    """
  end

  attr(:title, :string, required: true)
  attr(:value, :any, required: true)
  attr(:patch, :string, required: true)
  slot(:inner_block, required: true)

  defp card(assigns) do
    ~H"""
    <SaladUI.Card.card class="work-card admin-card report-metric">
      <h3><.link patch={@patch} class="work-inline-link">{@title}</.link></h3>
      <strong>{@value}</strong>
      <div class="work-hint report-comparison">{render_slot(@inner_block)}</div>
    </SaladUI.Card.card>
    """
  end

  attr(:points, :list, required: true)
  attr(:series, :atom, required: true)
  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  defp trend(assigns) do
    assigns = assign(assigns, charts: charts(assigns.points, assigns.series))

    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack" id="report-trend">
      <h2>{gettext("Динамика показателей")}</h2>
      <nav class="work-tabs" aria-label={gettext("Показатель графика")}>
        <.link
          :for={{series, title} <- metrics()}
          patch={link(@data, @params, %{"series" => series})}
          aria-current={if series == @series, do: "true"}
        >
          {title}
        </.link>
      </nav>
      <p class="work-hint">
        {if length(@points) > 0 && hd(@points).first == hd(@points).last &&
              Date.diff(List.last(@points).last, hd(@points).first) < 31,
            do: gettext("По дням"),
            else: gettext("По неделям. В таблице указаны точные границы каждого интервала.")}
      </p>
      <p :if={@charts == []} class="work-empty">{gettext("Нет данных для графика за выбранный период.")}</p>
      <div :for={{label, chart} <- @charts} class="report-chart">
        <h3>{label}</h3>
        <svg
          :if={chart.points != []}
          viewBox="0 0 600 144"
          aria-hidden="true"
          preserveAspectRatio="none"
        >
          <path d="M 12 12 V 132 H 588" class="report-chart-axis" fill="none" />
          <polyline :for={segment <- chart.segments} points={segment} fill="none" />
          <circle :for={{x, y} <- chart.points} cx={x} cy={y} r="3" />
        </svg>
        <p :if={chart.points == []} class="work-empty">{gettext("Нет данных для графика за выбранный период.")}</p>
        <div :if={chart.points != []} class="work-hint report-chart-range">
          <span>{chart.min}</span><span>{chart.max}</span>
        </div>
      </div>
      <details class="admin-detail">
        <summary>{gettext("Значения графика в таблице")}</summary>
        <.points_table points={@points} series={@series} />
      </details>
    </SaladUI.Card.card>
    """
  end

  defp charts(points, :revenue) do
    for currency <- currencies(points),
        do:
          {currency,
           coordinates(
             Enum.map(points, &get_in(&1.revenue, [currency, :net_minor])),
             &money(&1, currency)
           )}
  end

  defp charts(points, key) do
    raw = Enum.map(points, &number(&1, key))
    formatter = if key == :utilization, do: &percent/1, else: &to_string/1
    [{Keyword.fetch!(localized_metrics(), key), coordinates(raw, formatter)}]
  end

  defp coordinates(values, formatter) do
    actual = Enum.reject(values, &is_nil/1)

    if actual == [] do
      %{points: [], segments: [], min: nil, max: nil}
    else
      {min, max} = Enum.min_max_by(actual, &float/1)
      span = max(float(max) - float(min), 1.0e-12)

      points =
        values
        |> Enum.with_index()
        |> Enum.map(fn
          {nil, _} ->
            nil

          {value, index} ->
            x =
              if length(values) == 1,
                do: 300,
                else: 12 + round(576 * index / (length(values) - 1))

            {x,
             if(min == max, do: 72, else: 132 - round(120 * (float(value) - float(min)) / span))}
        end)

      lines =
        points
        |> Enum.chunk_by(&is_nil/1)
        |> Enum.reject(&(hd(&1) == nil))
        |> Enum.map(&Enum.map_join(&1, " ", fn {x, y} -> "#{x},#{y}" end))

      %{
        points: Enum.reject(points, &is_nil/1),
        segments: lines,
        min: formatter.(min),
        max: formatter.(max)
      }
    end
  end

  defp float(%Decimal{} = n), do: Decimal.to_float(n)
  defp float(n), do: n

  attr(:points, :list, required: true)
  attr(:series, :atom, required: true)

  defp points_table(assigns) do
    ~H"""
    <div
      class="report-table"
      tabindex="0"
      role="region"
      aria-label={gettext("Значения по интервалам")}
    >
      <SaladUI.Table.table id="report-series-values">
        <SaladUI.Table.table_header>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Интервал")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{Keyword.fetch!(metrics(), @series)}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head :if={@series == :utilization} {%{scope: "col"}}>{gettext("Занято, мин")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head :if={@series == :utilization} {%{scope: "col"}}>{gettext("Рабочее время, мин")}</SaladUI.Table.table_head>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_header>
        <SaladUI.Table.table_body>
          <SaladUI.Table.table_row :for={row <- @points}>
            <SaladUI.Table.table_head {%{scope: "row"}}>{period(row.first, row.last)}</SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{value(row, @series)}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell :if={@series == :utilization}>{row.occupied_minutes}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell :if={@series == :utilization}>{row.scheduled_minutes}</SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_body>
      </SaladUI.Table.table>
    </div>
    """
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  def sources(assigns) do
    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack">
      <h2>{gettext("Визиты по источникам")}</h2>
      <dl class="report-breakdown" id="report-sources">
        <div :for={{key, label} <- sources()}>
          <dt>
            <.link patch={link(@data, @params, %{"detail" => "visits", "source" => key})}>
              {label}
            </.link>
          </dt>
          <dd>{Map.get(@data.content.sources, key, 0)}</dd>
        </div>
      </dl>
    </SaladUI.Card.card>
    """
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  def details(assigns) do
    filters = filters(assigns.params)

    assigns =
      assign(assigns,
        filters: filters,
        title: Keyword.fetch!(localized_details(), filters.detail)
      )

    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack" id="analytics-detail">
      <.link patch={link(@data, @params, %{"detail" => nil})} class="work-inline-link">
        {gettext("Вернуться к показателям")}
      </.link>
      <h2>{@title}{slice_label(@filters)}</h2>
      <p class="work-hint">
        {detail_scope(@data, @filters.detail)} · {period(
          @data.filters["starts_on"],
          @data.filters["ends_on"]
        )}
      </p>
      <.utilization_detail :if={@filters.detail == :utilization} data={@data} params={@params} />
      <.visits_detail
        :if={@filters.detail in [:visits, :cancelled, :revenue]}
        data={@data}
        params={@params}
        filters={@filters}
      />
      <.groups_detail :if={@filters.detail == :groups} data={@data} params={@params} />
      <.audience_detail :if={@filters.detail == :audience} data={@data} params={@params} />
      <.renewal_detail :if={@filters.detail == :renewals} data={@data} params={@params} />
    </SaladUI.Card.card>
    """
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  defp utilization_detail(assigns) do
    ~H"""
    <% total = @data.content.totals %>
    <div
      class="report-table"
      tabindex="0"
      role="region"
      aria-label={gettext("Рабочее время и занятость по дням")}
    >
      <SaladUI.Table.table id="report-utilization-details">
        <SaladUI.Table.table_header>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Дата")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Филиал")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Занято, мин")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Рабочее время, мин")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Загрузка")}</SaladUI.Table.table_head>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_header>
        <SaladUI.Table.table_body>
          <SaladUI.Table.table_row :for={row <- @data.content.detail.rows}>
            <SaladUI.Table.table_head {%{scope: "row"}}>{row.day}</SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{branch(@data, row.branch_id).name}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{row.occupied_minutes}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{row.scheduled_minutes}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{percent(Reports.ratio(row.occupied_minutes, row.scheduled_minutes))}</SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_body>
        <tfoot>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "row", colspan: "2"}}>{gettext("За весь период")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{total.occupied_minutes}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{total.scheduled_minutes}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{percent(total.utilization)}</SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
        </tfoot>
      </SaladUI.Table.table>
    </div>
    <.next_page next={@data.content.detail.next} data={@data} params={@params} />
    """
  end

  defp slice_label(%{detail: :visits, status: status}) when not is_nil(status),
    do: " · " <> Keyword.fetch!(localized_statuses(), status)

  defp slice_label(%{detail: :visits, source: source}) when not is_nil(source),
    do: " · " <> Keyword.fetch!(localized_sources(), source)

  defp slice_label(_), do: ""

  defp detail_scope(data, :renewals), do: detail_scope(data, :branches) <> " · UTC"

  defp detail_scope(data, _),
    do: Enum.map_join(data.content.branches, ", ", &branch(data, &1.branch_id).name)

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:filters, :map, required: true)

  defp visits_detail(assigns) do
    ~H"""
    <% detail = @data.content.detail %>
    <p :if={detail.rows == []} class="work-empty">{gettext("Записей по выбранным фильтрам нет.")}</p>
    <div
      :if={detail.rows != []}
      class="report-table"
      tabindex="0"
      role="region"
      aria-label={gettext("Исходные визиты")}
    >
      <SaladUI.Table.table id="report-visit-details">
        <SaladUI.Table.table_header>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Визит")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Время")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Филиал")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Статус")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Источник")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head :if={@filters.detail == :revenue} {%{scope: "col"}}>{gettext("Получено · возвращено · итог")}</SaladUI.Table.table_head>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_header>
        <SaladUI.Table.table_body>
          <SaladUI.Table.table_row :for={row <- detail.rows}>
            <SaladUI.Table.table_head {%{scope: "row"}}>
              <.link
                navigate={JournalPaths.visit_path(@data.org.id, row.id, %{})}
                class="work-inline-link"
              >
                №{row.id}
              </.link>
            </SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{local(row.starts_at, branch(@data, row.branch_id))}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{branch(@data, row.branch_id).name}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{status_label(row.status)}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{source_label(row.source)}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell :if={@filters.detail == :revenue}>
              <div :for={{currency, funds} <- Enum.sort(row.revenue)}>
                {money(funds.charged_minor, currency)} · {money(funds.refunded_minor, currency)} · {money(
                  funds.net_minor,
                  currency
                )}
              </div>
            </SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_body>
      </SaladUI.Table.table>
    </div>
    <.next_page next={detail.next} data={@data} params={@params} />
    """
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  defp groups_detail(assigns) do
    ~H"""
    <% groups = @data.content.groups %>
    <% summary = groups.summary %>
    <form id="report-group-filters" phx-submit="group-filters" class="report-filters">
      <.field
        name="course"
        label={gettext("Курс или серия")}
        type="select"
        value={@params["course"]}
        options={[{gettext("Все"), ""} | groups.courses]}
      />
      <.field
        name="trainer"
        label={gettext("Тренер")}
        type="select"
        value={@params["trainer"]}
        options={[{gettext("Все"), ""} | groups.trainers]}
      />
      <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Загружаем…")}>
        {gettext("Показать")}
      </SaladUI.Button.button>
    </form>
    <p>
      {summary.visits} {gettext("из")} {summary.seats} {gettext("мест ·")} {percent(
        Reports.ratio(summary.visits, summary.seats)
      )}{gettext(". Ведомости закрыты для")} {summary.closed} {gettext("из")} {summary.completed} {gettext("занятий.")}
    </p>
    <p :if={groups.detail.rows == []} class="work-empty">{gettext("Завершённых занятий за этот период нет.")}</p>
    <div
      :if={groups.detail.rows != []}
      class="report-table"
      tabindex="0"
      role="region"
      aria-label={gettext("Посещаемость занятий")}
    >
      <SaladUI.Table.table id="report-group-details">
        <SaladUI.Table.table_header>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Занятие")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Время")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Филиал")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Тренер")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Мест")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Явка")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Заполняемость")}</SaladUI.Table.table_head>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_header>
        <SaladUI.Table.table_body>
          <SaladUI.Table.table_row :for={row <- groups.detail.rows}>
            <% branch = branch(@data, row.branch_id) %>
            <SaladUI.Table.table_head {%{scope: "row"}}>
              <.link
                :if={:group_classes in @data.org.enabled_blocks}
                navigate={
                  GroupsLive.from_journal(@data.org.id, branch.id, row.id, %{
                    "day" => Analytics.local_time(row.starts_at, branch) |> DateTime.to_date()
                  })
                }
                class="work-inline-link"
              >
                {row.course}
              </.link>
              <span :if={:group_classes not in @data.org.enabled_blocks}>{row.course}</span>
            </SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{local(row.starts_at, branch)}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{branch.name}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{row.trainer}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{row.seats || "—"}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{row.visits}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>
              {if row.seats,
                do: percent(Reports.ratio(row.visits, row.seats)),
                else: gettext("Учёт не завершён")}
            </SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_body>
      </SaladUI.Table.table>
    </div>
    <.next_page next={groups.detail.next} data={@data} params={@params} />
    """
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  defp audience_detail(assigns) do
    ~H"""
    <% audience = @data.content.audience %>
    <div
      class="report-table"
      tabindex="0"
      role="region"
      aria-label={gettext("Новые и повторные клиенты")}
    >
      <SaladUI.Table.table id="report-audience-totals">
        <SaladUI.Table.table_header>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Группа")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Клиентов")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Посещений")}</SaladUI.Table.table_head>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_header>
        <SaladUI.Table.table_body>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "row"}}>{gettext("Новые")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{audience.new.customers}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{audience.new.visits}</SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "row"}}>{gettext("Вернувшиеся")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{audience.returning.customers}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{audience.returning.visits}</SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_body>
      </SaladUI.Table.table>
    </div>
    <p class="work-hint">
      {gettext("В отчёт входят визиты с явной отметкой «Пришёл». Предыдущие посещения ищем в выбранных филиалах.")} {if audience.history_since,
        do:
          gettext("Самая ранняя прежняя явка среди клиентов периода — %{value1} (UTC).", value1: Calendar.strftime(audience.history_since, "%d.%m.%Y")),
        else: gettext("Для клиентов периода прежних подтверждённых явок не найдено.")}
    </p>
    <div
      :if={audience.detail && audience.detail.rows != []}
      class="report-table"
      tabindex="0"
      role="region"
      aria-label={gettext("Клиенты с подтверждённой явкой")}
    >
      <SaladUI.Table.table id="report-audience-details">
        <SaladUI.Table.table_header>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Клиент")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Группа")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Посещений")}</SaladUI.Table.table_head>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_header>
        <SaladUI.Table.table_body>
          <SaladUI.Table.table_row :for={row <- audience.detail.rows}>
            <SaladUI.Table.table_head {%{scope: "row"}}>
              <.link
                navigate={
                  OperationsLive.path(@data.org.id, :clients, row.branch_id, %{"client" => row.id})
                }
                class="work-inline-link"
              >
                {row.name}
              </.link>
            </SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{if row.returning, do: gettext("Вернувшийся"), else: gettext("Новый")}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{row.visits}</SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_body>
      </SaladUI.Table.table>
    </div>
    <p class="work-hint">{gettext("В списке показаны карточки клиентов, доступные вашей роли.")}</p>
    <.next_page :if={audience.detail} next={audience.detail.next} data={@data} params={@params} />
    """
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  defp renewal_detail(assigns) do
    ~H"""
    <% renewals = @data.content.renewals %>
    <p>{renewal_value(renewals.summary)} · {renewal_counts(renewals.summary)}</p>
    <p class="work-hint">
      {gettext("Учитываются оплаченные абонементы на конкретную услугу с истёкшим сроком. Окно наблюдения — 30 дней. Отслеживание явных связей началось")} {Calendar.strftime(
        renewals.tracking,
        "%d.%m.%Y %H:%M"
      )} UTC.
    </p>
    <p :if={renewals.detail.rows == []} class="work-empty">
      {gettext("Завершившихся абонементов за этот период нет.")}
    </p>
    <div
      :if={renewals.detail.rows != []}
      class="report-table"
      tabindex="0"
      role="region"
      aria-label={gettext("Продления абонементов")}
    >
      <SaladUI.Table.table id="report-renewal-details">
        <SaladUI.Table.table_header>
          <SaladUI.Table.table_row>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Абонемент")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Окончание срока, UTC")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Результат")}</SaladUI.Table.table_head>
            <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Следующая продажа")}</SaladUI.Table.table_head>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_header>
        <SaladUI.Table.table_body>
          <SaladUI.Table.table_row :for={row <- renewals.detail.rows}>
            <SaladUI.Table.table_head {%{scope: "row"}}>№{row.id}</SaladUI.Table.table_head>
            <SaladUI.Table.table_cell>{Calendar.strftime(row.expires_at, "%d.%m.%Y %H:%M")}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>{renewal_status(row)}</SaladUI.Table.table_cell>
            <SaladUI.Table.table_cell>
              <.link
                :if={row.next_attempt_id && :payments in @data.org.enabled_blocks}
                navigate={
                  FinanceLive.path(@data.org.id, :payments, row.branch_id, %{
                    "detail" => row.next_attempt_id
                  })
                }
                class="work-inline-link"
              >
                {gettext("Абонемент №")}{row.next_id} · {Calendar.strftime(row.purchased_at, "%d.%m.%Y %H:%M")} UTC
              </.link>
              <span :if={row.next_attempt_id && :payments not in @data.org.enabled_blocks}>
                {gettext("Абонемент №")}{row.next_id}
              </span>
              <span :if={!row.next_attempt_id}>—</span>
            </SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_body>
      </SaladUI.Table.table>
    </div>
    <.next_page next={renewals.detail.next} data={@data} params={@params} />
    """
  end

  defp renewal_status(%{tracked: false}), do: gettext("Неполная история")
  defp renewal_status(%{mature: false}), do: gettext("Окно ещё открыто")
  defp renewal_status(%{next_id: nil}), do: gettext("Продление не зафиксировано")
  defp renewal_status(_), do: gettext("Продлён")

  attr(:next, :any, required: true)
  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  defp next_page(assigns) do
    ~H"""
    <.link
      :if={@next}
      patch={link(@data, @params, pagination(@params, @next))}
      class="work-inline-link"
    >
      {gettext("Следующие 25")}
    </.link>
    """
  end

  defp pagination(params, {at, id}),
    do:
      Map.put(
        Map.take(params, ~w(course trainer status source)),
        "cursor",
        "#{DateTime.to_iso8601(at)},#{id}"
      )

  defp branch(data, id), do: Enum.find(data.branches, &(&1.id == id))

  defp local(at, branch),
    do: at |> Analytics.local_time(branch) |> Calendar.strftime("%d.%m.%Y %H:%M")

  defp period(first, last) when first == last, do: to_string(first)
  defp period(first, last), do: "#{first} — #{last}"

  defp audience_ratio(audience),
    do:
      Reports.ratio(
        audience.returning.customers,
        audience.new.customers + audience.returning.customers
      )

  defp renewal_value(row), do: percent(Reports.ratio(row.renewed, row.mature))

  defp renewal_counts(row),
    do:
      gettext(
        "%{row_expired} завершились · %{row_renewed} продлено из %{row_mature} · %{row_waiting} ждут закрытия окна · %{row_uncovered} с неполной историей",
        row_expired: row.expired,
        row_renewed: row.renewed,
        row_mature: row.mature,
        row_waiting: row.waiting,
        row_uncovered: row.uncovered
      )

  defp value(report, :revenue), do: net(report.revenue)
  defp value(report, :utilization), do: percent(report.utilization)
  defp value(report, key), do: number(report, key)
  defp number(report, :visits), do: total_visits(report)
  defp number(report, :cancelled), do: Map.get(report.visits, :cancelled, 0)
  defp number(report, :utilization), do: report.utilization

  def total_visits(report), do: Enum.sum(Map.values(report.visits))
  def percent(nil), do: gettext("Нет данных")
  def percent(ratio), do: decimal(Decimal.mult(ratio, 100)) <> " %"

  defp decimal(number),
    do:
      number
      |> Decimal.round(1)
      |> Decimal.normalize()
      |> Decimal.to_string(:normal)
      |> String.replace(".", ",")

  def net(revenue) when map_size(revenue) == 0, do: gettext("Нет данных")

  def net(revenue),
    do:
      revenue
      |> Enum.sort()
      |> Enum.map_join(" · ", fn {currency, row} -> money(row.net_minor, currency) end)

  defp currencies(rows),
    do: rows |> Enum.flat_map(&Map.keys(&1.revenue)) |> Enum.uniq() |> Enum.sort()

  defp comparison(now, before, :utilization) do
    change =
      if now.utilization && before.utilization do
        delta = now.utilization |> Decimal.sub(before.utilization) |> Decimal.mult(100)
        signed(delta, &decimal/1) <> gettext(" п. п.")
      else
        "—"
      end

    [
      gettext("Ранее: %{value1} · изменение %{change}",
        value1: percent(before.utilization),
        change: change
      )
    ]
  end

  defp comparison(now, before, :revenue) do
    case currencies([now, before]) do
      [] ->
        [gettext("Ранее: нет данных · изменение —")]

      currencies ->
        Enum.map(currencies, fn currency ->
          current = get_in(now.revenue, [currency, :net_minor])
          prior = get_in(before.revenue, [currency, :net_minor])
          format = &money(&1, currency)
          change(current, prior, format)
        end)
    end
  end

  defp comparison(now, before, key),
    do: [change(number(now, key), number(before, key), &to_string/1)]

  defp change(nil, previous, format),
    do:
      gettext("Сейчас: нет данных · ранее: %{previous} · изменение —",
        previous: shown(previous, format)
      )

  defp change(current, nil, format),
    do:
      gettext("Сейчас: %{current} · ранее: нет данных · изменение —",
        current: format.(current)
      )

  defp change(current, previous, format) do
    diff = current - previous

    relative =
      if previous == 0,
        do: "—",
        else: signed(Decimal.mult(Reports.ratio(diff, abs(previous)), 100), &decimal/1) <> " %"

    gettext("Ранее: %{previous} · изменение %{change} (%{relative})",
      previous: format.(previous),
      change: signed(diff, format),
      relative: relative
    )
  end

  defp shown(nil, _), do: gettext("нет данных")
  defp shown(value, format), do: format.(value)

  defp signed(%Decimal{} = val, format),
    do: if(Decimal.gt?(val, 0), do: "+" <> format.(val), else: format.(val))

  defp signed(val, format), do: if(val > 0, do: "+" <> format.(val), else: format.(val))
end
