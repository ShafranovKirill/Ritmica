defmodule RitmicaWeb.AnalyticsComponents do
  @moduledoc false
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.ReportWorkspace, only: [target: 2, period_link: 1, money: 2]

  alias Ritmica.Reports
  alias Ritmica.Reports.Analytics
  alias RitmicaWeb.{FinanceLive, GroupsLive, JournalPaths, OperationsLive}

  @metrics [visits: "Визиты", cancelled: "Отмены", utilization: "Загрузка", revenue: "Выручка"]
  @details @metrics ++
             [
               groups: "Посещаемость групп",
               audience: "Новые и повторные клиенты",
               renewals: "Продления абонементов"
             ]
  @statuses [
    confirmed: "Подтверждённые",
    completed: "Завершённые",
    no_show: "Неявки",
    cancelled: "Отменённые"
  ]
  @sources [staff: "Сотрудник", guest: "Гостевая запись", customer: "Запись клиента"]

  defp metrics, do: @metrics
  defp sources, do: @sources
  defp status_label(status), do: Keyword.get(@statuses, status)
  defp source_label(source), do: Keyword.get(@sources, source)

  def filters(params) do
    %{
      series: choice(@metrics, params["series"]) || :visits,
      detail: choice(@details, params["detail"]),
      status: choice(@statuses, params["status"]),
      source: choice(@sources, params["source"]),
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

  def overview(assigns) do
    %{totals: now, previous: before} = assigns.data.content
    assigns = assign(assigns, now: now, before: before, series: filters(assigns.params).series)

    ~H"""
    <p id="report-comparison-period" class="work-hint">
      Сравнение с предыдущим периодом · {period(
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
          {@now.occupied_minutes} из {@now.scheduled_minutes} мин · ранее {@before.occupied_minutes} из {@before.scheduled_minutes} мин
        </span>
        <span :if={key == :utilization && is_nil(@now.utilization)}>
          За выбранный период нет рассчитанных рабочих минут.
        </span>
        <span :if={key == :revenue}>
          Оплаты за визиты, начавшиеся в выбранном периоде, за вычетом возвратов по ним.
        </span>
      </.card>
    </div>
    <.trend points={@data.content.points} series={@series} data={@data} params={@params} />
    <div class="report-extra-metrics">
      <% groups = @data.content.groups.summary %>
      <% audience = @data.content.audience %>
      <.card
        title="Заполняемость групп"
        value={percent(Reports.ratio(groups.visits, groups.seats))}
        patch={link(@data, @params, %{"detail" => "groups"})}
      >
        {groups.visits} из {groups.seats} мест · ведомости закрыты для {groups.closed} из {groups.completed} занятий
      </.card>
      <.card
        title="Повторные посещения"
        value={percent(audience_ratio(audience))}
        patch={link(@data, @params, %{"detail" => "audience"})}
      >
        {audience.returning.customers} вернувшихся · {audience.new.customers} новых
      </.card>
      <.card
        :if={@data.content.renewals}
        title="Продления абонементов"
        value={renewal_value(@data.content.renewals.summary)}
        patch={link(@data, @params, %{"detail" => "renewals"})}
      >
        Вся организация · UTC<br />{renewal_counts(@data.content.renewals.summary)}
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
    <section class="work-card admin-card report-metric">
      <h3><.link patch={@patch} class="work-inline-link">{@title}</.link></h3>
      <strong>{@value}</strong>
      <div class="work-hint report-comparison">{render_slot(@inner_block)}</div>
    </section>
    """
  end

  attr(:points, :list, required: true)
  attr(:series, :atom, required: true)
  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  defp trend(assigns) do
    assigns = assign(assigns, charts: charts(assigns.points, assigns.series))

    ~H"""
    <section class="work-card admin-card admin-stack" id="report-trend">
      <h2>Динамика показателей</h2>
      <nav class="work-tabs" aria-label="Показатель графика">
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
            do: "По дням",
            else: "По неделям. В таблице указаны точные границы каждого интервала."}
      </p>
      <p :if={@charts == []} class="work-empty">Нет данных для графика за выбранный период.</p>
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
        <p :if={chart.points == []} class="work-empty">Нет данных для графика за выбранный период.</p>
        <div :if={chart.points != []} class="work-hint report-chart-range">
          <span>{chart.min}</span><span>{chart.max}</span>
        </div>
      </div>
      <details class="admin-detail">
        <summary>Значения графика в таблице</summary>
        <.points_table points={@points} series={@series} />
      </details>
    </section>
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
    [{Keyword.fetch!(@metrics, key), coordinates(raw, formatter)}]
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
      aria-label="Значения по интервалам"
    >
      <table id="report-series-values">
        <thead>
          <tr>
            <th scope="col">Интервал</th>
            <th scope="col">{Keyword.fetch!(metrics(), @series)}</th>
            <th :if={@series == :utilization} scope="col">Занято, мин</th>
            <th :if={@series == :utilization} scope="col">Рабочее время, мин</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @points}>
            <th scope="row">{period(row.first, row.last)}</th>
            <td>{value(row, @series)}</td>
            <td :if={@series == :utilization}>{row.occupied_minutes}</td>
            <td :if={@series == :utilization}>{row.scheduled_minutes}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  def sources(assigns) do
    ~H"""
    <section class="work-card admin-card admin-stack">
      <h2>Визиты по источникам</h2>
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
    </section>
    """
  end

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)

  def details(assigns) do
    filters = filters(assigns.params)
    assigns = assign(assigns, filters: filters, title: Keyword.fetch!(@details, filters.detail))

    ~H"""
    <section class="work-card admin-card admin-stack" id="analytics-detail">
      <.link patch={link(@data, @params, %{"detail" => nil})} class="work-inline-link">
        Вернуться к показателям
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
    </section>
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
      aria-label="Рабочее время и занятость по дням"
    >
      <table id="report-utilization-details">
        <thead>
          <tr>
            <th scope="col">Дата</th>
            <th scope="col">Филиал</th>
            <th scope="col">Занято, мин</th>
            <th scope="col">Рабочее время, мин</th>
            <th scope="col">Загрузка</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @data.content.detail.rows}>
            <th scope="row">{row.day}</th>
            <td>{branch(@data, row.branch_id).name}</td>
            <td>{row.occupied_minutes}</td>
            <td>{row.scheduled_minutes}</td>
            <td>{percent(Reports.ratio(row.occupied_minutes, row.scheduled_minutes))}</td>
          </tr>
        </tbody>
        <tfoot>
          <tr>
            <th scope="row" colspan="2">За весь период</th>
            <td>{total.occupied_minutes}</td>
            <td>{total.scheduled_minutes}</td>
            <td>{percent(total.utilization)}</td>
          </tr>
        </tfoot>
      </table>
    </div>
    <.next_page next={@data.content.detail.next} data={@data} params={@params} />
    """
  end

  defp slice_label(%{detail: :visits, status: status}) when not is_nil(status),
    do: " · " <> Keyword.fetch!(@statuses, status)

  defp slice_label(%{detail: :visits, source: source}) when not is_nil(source),
    do: " · " <> Keyword.fetch!(@sources, source)

  defp slice_label(_), do: ""

  defp detail_scope(_data, :renewals), do: "Вся организация · UTC"

  defp detail_scope(data, _),
    do: Enum.map_join(data.content.branches, ", ", &branch(data, &1.branch_id).name)

  attr(:data, :map, required: true)
  attr(:params, :map, required: true)
  attr(:filters, :map, required: true)

  defp visits_detail(assigns) do
    ~H"""
    <% detail = @data.content.detail %>
    <p :if={detail.rows == []} class="work-empty">Записей по выбранным фильтрам нет.</p>
    <div
      :if={detail.rows != []}
      class="report-table"
      tabindex="0"
      role="region"
      aria-label="Исходные визиты"
    >
      <table id="report-visit-details">
        <thead>
          <tr>
            <th scope="col">Визит</th>
            <th scope="col">Время</th>
            <th scope="col">Филиал</th>
            <th scope="col">Статус</th>
            <th scope="col">Источник</th>
            <th :if={@filters.detail == :revenue} scope="col">Получено · возвращено · итог</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- detail.rows}>
            <th scope="row">
              <.link
                navigate={JournalPaths.visit_path(@data.org.id, row.id, %{})}
                class="work-inline-link"
              >
                №{row.id}
              </.link>
            </th>
            <td>{local(row.starts_at, branch(@data, row.branch_id))}</td>
            <td>{branch(@data, row.branch_id).name}</td>
            <td>{status_label(row.status)}</td>
            <td>{source_label(row.source)}</td>
            <td :if={@filters.detail == :revenue}>
              <div :for={{currency, funds} <- Enum.sort(row.revenue)}>
                {money(funds.charged_minor, currency)} · {money(funds.refunded_minor, currency)} · {money(
                  funds.net_minor,
                  currency
                )}
              </div>
            </td>
          </tr>
        </tbody>
      </table>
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
        label="Курс или серия"
        type="select"
        value={@params["course"]}
        options={[{"Все", ""} | groups.courses]}
      />
      <.field
        name="trainer"
        label="Тренер"
        type="select"
        value={@params["trainer"]}
        options={[{"Все", ""} | groups.trainers]}
      />
      <button class="work-button work-primary" phx-disable-with="Загружаем…">
        Показать
      </button>
    </form>
    <p>
      {summary.visits} из {summary.seats} мест · {percent(
        Reports.ratio(summary.visits, summary.seats)
      )}.
      Ведомости закрыты для {summary.closed} из {summary.completed} занятий.
    </p>
    <p :if={groups.detail.rows == []} class="work-empty">Завершённых занятий за этот период нет.</p>
    <div
      :if={groups.detail.rows != []}
      class="report-table"
      tabindex="0"
      role="region"
      aria-label="Посещаемость занятий"
    >
      <table id="report-group-details">
        <thead>
          <tr>
            <th scope="col">Занятие</th>
            <th scope="col">Время</th>
            <th scope="col">Филиал</th>
            <th scope="col">Тренер</th>
            <th scope="col">Мест</th>
            <th scope="col">Явка</th>
            <th scope="col">Заполняемость</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- groups.detail.rows}>
            <% branch = branch(@data, row.branch_id) %>
            <th scope="row">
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
            </th>
            <td>{local(row.starts_at, branch)}</td>
            <td>{branch.name}</td>
            <td>{row.trainer}</td>
            <td>{row.seats || "—"}</td>
            <td>{row.visits}</td>
            <td>
              {if row.seats,
                do: percent(Reports.ratio(row.visits, row.seats)),
                else: "Учёт не завершён"}
            </td>
          </tr>
        </tbody>
      </table>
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
      aria-label="Новые и повторные клиенты"
    >
      <table id="report-audience-totals">
        <thead>
          <tr>
            <th scope="col">Группа</th>
            <th scope="col">Клиентов</th>
            <th scope="col">Посещений</th>
          </tr>
        </thead>
        <tbody>
          <tr>
            <th scope="row">Новые</th>
            <td>{audience.new.customers}</td>
            <td>{audience.new.visits}</td>
          </tr>
          <tr>
            <th scope="row">Вернувшиеся</th>
            <td>{audience.returning.customers}</td>
            <td>{audience.returning.visits}</td>
          </tr>
        </tbody>
      </table>
    </div>
    <p class="work-hint">
      В отчёт входят визиты с явной отметкой «Пришёл». Предыдущие посещения ищем в выбранных филиалах. {if audience.history_since,
        do:
          "Самая ранняя прежняя явка среди клиентов периода — #{Calendar.strftime(audience.history_since, "%d.%m.%Y")} (UTC).",
        else: "Для клиентов периода прежних подтверждённых явок не найдено."}
    </p>
    <div
      :if={audience.detail && audience.detail.rows != []}
      class="report-table"
      tabindex="0"
      role="region"
      aria-label="Клиенты с подтверждённой явкой"
    >
      <table id="report-audience-details">
        <thead>
          <tr>
            <th scope="col">Клиент</th>
            <th scope="col">Группа</th>
            <th scope="col">Посещений</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- audience.detail.rows}>
            <th scope="row">
              <.link
                navigate={
                  OperationsLive.path(@data.org.id, :clients, row.branch_id, %{"client" => row.id})
                }
                class="work-inline-link"
              >
                {row.name}
              </.link>
            </th>
            <td>{if row.returning, do: "Вернувшийся", else: "Новый"}</td>
            <td>{row.visits}</td>
          </tr>
        </tbody>
      </table>
    </div>
    <p class="work-hint">В списке показаны карточки клиентов, доступные вашей роли.</p>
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
      Учитываются оплаченные абонементы на конкретную услугу с истёкшим сроком.
      Окно наблюдения — 30 дней. Отслеживание явных связей началось {Calendar.strftime(
        renewals.tracking,
        "%d.%m.%Y %H:%M"
      )} UTC.
    </p>
    <p :if={renewals.detail.rows == []} class="work-empty">
      Завершившихся абонементов за этот период нет.
    </p>
    <div
      :if={renewals.detail.rows != []}
      class="report-table"
      tabindex="0"
      role="region"
      aria-label="Продления абонементов"
    >
      <table id="report-renewal-details">
        <thead>
          <tr>
            <th scope="col">Абонемент</th>
            <th scope="col">Окончание срока, UTC</th>
            <th scope="col">Результат</th>
            <th scope="col">Следующая продажа</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- renewals.detail.rows}>
            <th scope="row">№{row.id}</th>
            <td>{Calendar.strftime(row.expires_at, "%d.%m.%Y %H:%M")}</td>
            <td>{renewal_status(row)}</td>
            <td>
              <.link
                :if={row.next_attempt_id && :payments in @data.org.enabled_blocks}
                navigate={
                  FinanceLive.path(@data.org.id, :payments, row.branch_id, %{
                    "detail" => row.next_attempt_id
                  })
                }
                class="work-inline-link"
              >
                Абонемент №{row.next_id} · {Calendar.strftime(row.purchased_at, "%d.%m.%Y %H:%M")} UTC
              </.link>
              <span :if={row.next_attempt_id && :payments not in @data.org.enabled_blocks}>
                Абонемент №{row.next_id}
              </span>
              <span :if={!row.next_attempt_id}>—</span>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <.next_page next={renewals.detail.next} data={@data} params={@params} />
    """
  end

  defp renewal_status(%{tracked: false}), do: "Неполная история"
  defp renewal_status(%{mature: false}), do: "Окно ещё открыто"
  defp renewal_status(%{next_id: nil}), do: "Продление не зафиксировано"
  defp renewal_status(_), do: "Продлён"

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
      Следующие 25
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
      "#{row.expired} завершились · #{row.renewed} продлено из #{row.mature} · #{row.waiting} ждут закрытия окна · #{row.uncovered} с неполной историей"

  defp value(report, :revenue), do: net(report.revenue)
  defp value(report, :utilization), do: percent(report.utilization)
  defp value(report, key), do: number(report, key)
  defp number(report, :visits), do: total_visits(report)
  defp number(report, :cancelled), do: Map.get(report.visits, :cancelled, 0)
  defp number(report, :utilization), do: report.utilization

  def total_visits(report), do: Enum.sum(Map.values(report.visits))
  def percent(nil), do: "Нет данных"
  def percent(ratio), do: decimal(Decimal.mult(ratio, 100)) <> " %"

  defp decimal(number),
    do:
      number
      |> Decimal.round(1)
      |> Decimal.normalize()
      |> Decimal.to_string(:normal)
      |> String.replace(".", ",")

  def net(revenue) when map_size(revenue) == 0, do: "Нет данных"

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
        signed(delta, &decimal/1) <> " п. п."
      else
        "—"
      end

    ["Ранее: #{percent(before.utilization)} · изменение #{change}"]
  end

  defp comparison(now, before, :revenue) do
    case currencies([now, before]) do
      [] ->
        ["Ранее: нет данных · изменение —"]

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
    do: "Сейчас: нет данных · ранее: #{shown(previous, format)} · изменение —"

  defp change(current, nil, format),
    do: "Сейчас: #{format.(current)} · ранее: нет данных · изменение —"

  defp change(current, previous, format) do
    diff = current - previous

    relative =
      if previous == 0,
        do: "—",
        else: signed(Decimal.mult(Reports.ratio(diff, abs(previous)), 100), &decimal/1) <> " %"

    "Ранее: #{format.(previous)} · изменение #{signed(diff, format)} (#{relative})"
  end

  defp shown(nil, _), do: "нет данных"
  defp shown(value, format), do: format.(value)

  defp signed(%Decimal{} = val, format),
    do: if(Decimal.gt?(val, 0), do: "+" <> format.(val), else: format.(val))

  defp signed(val, format), do: if(val > 0, do: "+" <> format.(val), else: format.(val))
end
