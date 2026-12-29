defmodule RitmicaWeb.ReportBoardEditor do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.Reports.CardSelection
  alias RitmicaWeb.{AdminFields, Values}

  @impl true
  def update(assigns, socket) do
    scope = {assigns.org, assigns.first, assigns.last, assigns.filters}

    socket =
      if socket.assigns[:export_scope] == scope,
        do: socket,
        else: assign(socket, exports: %{}, export_scope: scope)

    socket =
      socket
      |> assign(assigns)
      |> assign_new(:board_id, fn -> nil end)
      |> assign_new(:extra_filters, fn -> %{} end)
      |> assign_new(:options, fn -> report_options(assigns) end)
      |> assign_new(:query, fn -> "" end)
      |> assign_new(:exports, fn -> %{} end)
      |> assign(:error, nil)

    {:ok, refresh(socket)}
  end

  defp refresh(%{assigns: a} = socket) do
    with {:ok, boards} <- Ritmica.Reports.boards(a.actor, a.org) do
      selected = Enum.find(boards, &(&1.id == a.board_id)) || List.first(boards)

      view =
        if selected do
          case Ritmica.Reports.board(a.actor, a.org, selected.id) do
            {:ok, view} -> view
            _ -> nil
          end
        end

      cards =
        if view do
          for row <- view.board.cards, !row["hidden"] do
            {row,
             Ritmica.Reports.board_card(
               a.actor,
               a.org,
               view.board.id,
               row["number"],
               a.first,
               a.last,
               Map.merge(a.filters, a.extra_filters)
             )}
          end
        else
          []
        end

      recipients =
        if view && view.role == :owner do
          case Ritmica.Identity.team(a.actor, a.org) do
            {:ok, %{members: members}} ->
              for {member, name} <- members,
                  member.account_id != a.actor,
                  do: {name, member.account_id}

            _ ->
              []
          end
        else
          []
        end

      visible_exports =
        for {row, {:ok, report}} <- cards, do: {selected.id, row["number"], report.filters}

      assign(socket,
        exports: Map.take(a.exports, visible_exports),
        boards: boards,
        view: view,
        board_id: selected && selected.id,
        cards: cards,
        recipients: recipients
      )
    else
      _ ->
        assign(socket,
          boards: [],
          cards: [],
          view: nil,
          board_id: nil,
          error: gettext("Доска недоступна.")
        )
    end
  end

  defp report_options(a) do
    for {key, fetch} <- [
          {"category_ids", &Ritmica.Catalog.branch_categories/3},
          {"service_ids", &Ritmica.Catalog.branch_services/3}
        ],
        into: %{} do
      rows =
        for b <- a.branches, {:ok, rows} <- [fetch.(a.actor, a.org, b.id)], row <- rows, do: row

      {key, rows |> Enum.uniq_by(& &1.id) |> Enum.map(&{&1.name, &1.id}) |> Enum.sort()}
    end
  end

  @impl true
  def handle_event("filter-board", params, socket) do
    a = socket.assigns

    ids =
      for key <- ["category_ids", "service_ids"],
          {_, id} <- a.options[key],
          to_string(id) == params[key],
          into: %{},
          do: {key, [id]}

    extra =
      for {key, value} <- [
            {"day_type",
             if(params["day_type"] in ["weekday", "weekend"], do: params["day_type"])},
            {"hours",
             %{
               "morning" => Enum.to_list(0..11),
               "day" => Enum.to_list(12..17),
               "evening" => Enum.to_list(18..23)
             }[params["hours"]]},
            {"cash_kinds",
             if(params["cash_kinds"] in ["charge", "refund"], do: [params["cash_kinds"]])}
          ],
          value != nil,
          into: ids,
          do: {key, value}

    {:noreply, refresh(assign(socket, extra_filters: extra, exports: %{}))}
  end

  def handle_event("search", %{"q" => query}, socket)
      when is_binary(query) and byte_size(query) <= 640,
      do: {:noreply, assign(socket, query: query)}

  def handle_event("export", %{"number" => raw}, %{assigns: a} = socket) do
    number = AdminFields.id(raw)

    with {_, {:ok, report}} <- Enum.find(a.cards, fn {r, _} -> r["number"] == number end),
         {:ok, file} <-
           Ritmica.Reports.queue_export(a.actor, a.org, number, a.first, a.last, report.filters) do
      {:noreply,
       assign(socket, exports: Map.put(a.exports, {a.board_id, number, report.filters}, file))}
    else
      _ -> {:noreply, assign(socket, error: gettext("Не удалось поставить выгрузку в очередь."))}
    end
  end

  def handle_event("create", %{"name" => name}, %{assigns: a} = socket) do
    case Ritmica.Reports.create_board(a.actor, a.org, name) do
      {:ok, board} -> {:noreply, refresh(assign(socket, board_id: board.id, error: nil))}
      _ -> {:noreply, assign(socket, error: gettext("Проверьте название доски."))}
    end
  end

  def handle_event("choose", %{"board" => id}, socket),
    do: {:noreply, refresh(assign(socket, board_id: id))}

  def handle_event(event, p, %{assigns: %{view: %{board: board}} = a} = socket)
      when event in ["preset", "save-preset", "share", "goal"] do
    result =
      case event do
        "preset" ->
          Ritmica.Reports.select_board_preset(
            a.actor,
            a.org,
            board.id,
            if(p["preset"] != "", do: p["preset"])
          )

        "save-preset" ->
          Ritmica.Reports.save_board(a.actor, a.org, board.id, board.revision, %{
            presets: Map.put(board.presets, p["name"], Map.merge(a.filters, a.extra_filters))
          })

        "share" ->
          with account when is_integer(account) <- AdminFields.id(p["account"]),
               role when not is_nil(role) <-
                 %{"viewer" => :viewer, "editor" => :editor, "remove" => :remove}[p["role"]] do
            Ritmica.Reports.share_board(a.actor, a.org, board.id, board.revision, account, role)
          end

        "goal" ->
          with number when is_integer(number) <- AdminFields.id(p["number"]),
               {_, {:ok, report}} <- Enum.find(a.cards, fn {r, _} -> r["number"] == number end),
               %{series: series, unit: unit} <-
                 Enum.find(report.totals, &(Jason.encode!([&1.series, &1.unit]) == p["series"])),
               {value, ""} when value > 0 <- Float.parse(p["target"] || "") do
            goal = %{
              "number" => number,
              "series" => series,
              "unit" => unit,
              "target" => value,
              "period" => p["period"],
              "start" => p["start"],
              "filters" => report.filters
            }

            goals =
              Enum.reject(
                board.goals,
                &(Map.take(&1, ~w(number series unit start period filters)) ==
                    Map.take(goal, ~w(number series unit start period filters)))
              )

            Ritmica.Reports.save_board(a.actor, a.org, board.id, board.revision, %{
              goals: goals ++ [goal]
            })
          end
      end

    message =
      unless match?({:ok, _}, result),
        do: gettext("Проверьте значения и права редактирования доски.")

    {:noreply, refresh(assign(socket, error: message, exports: %{}))}
  end

  def handle_event(event, params, %{assigns: %{view: %{board: board}} = a} = socket) do
    result =
      with {:ok, cards} <- edit(event, params, board.cards, a.branches) do
        Ritmica.Reports.save_board(a.actor, a.org, board.id, board.revision, %{cards: cards})
      end

    error =
      if !match?({:ok, _}, result),
        do: gettext("Доска изменилась или действие недоступно. Проверьте раскладку.")

    {:noreply, refresh(assign(socket, error: error))}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp edit("hide", %{"number" => raw}, cards, _) do
    {:ok,
     Enum.map(cards, fn row ->
       if row["number"] == AdminFields.id(raw), do: Map.update!(row, "hidden", &(!&1)), else: row
     end)}
  end

  defp edit("add", %{"number" => raw}, cards, _) do
    n = AdminFields.id(raw)

    CardSelection.add(cards, n)
  end

  defp edit("drop", %{"item" => item, "target" => target}, cards, _) do
    with i when is_integer(i) <- Enum.find_index(cards, &(&1["number"] == AdminFields.id(item))),
         j when is_integer(j) <- Enum.find_index(cards, &(&1["number"] == AdminFields.id(target))) do
      {row, rest} = List.pop_at(cards, i)
      {:ok, List.insert_at(rest, j, row)}
    else
      _ -> :error
    end
  end

  defp edit(
         "configure",
         %{"number" => raw, "branch" => branch, "width" => width},
         cards,
         branches
       ) do
    n = AdminFields.id(raw)

    if branch == "" || Enum.any?(branches, &(to_string(&1.id) == branch)) do
      {:ok,
       Enum.map(cards, fn row ->
         if row["number"] == n do
           row = Map.put(row, "width", width)

           if branch == "",
             do: Map.delete(row, "filters"),
             else: Map.put(row, "filters", %{"branch_ids" => [AdminFields.id(branch)]})
         else
           row
         end
       end)}
    else
      :error
    end
  end

  defp edit("remove", %{"number" => raw}, cards, _),
    do: {:ok, Enum.reject(cards, &(&1["number"] == AdminFields.id(raw)))}

  defp edit(_, _, _, _), do: :error

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="admin-stack">
      <h2>{gettext("Доски отчётов")}</h2>
      <p :if={@error} role="alert">{@error}</p>
      <form class="admin-actions" phx-submit="create" phx-target={@myself}>
        <AdminFields.field name="name" label={gettext("Название новой доски")} maxlength="100" required />
        <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Создать доску")}</RitmicaWeb.WorkplaceControls.button>
      </form>
      <form :if={@view} phx-change="choose" phx-target={@myself}>
        <AdminFields.field id={@id <> "-select"} name="board" type="select" label={gettext("Доска")} value={@board_id} options={AdminFields.options(@boards)} />
      </form>
      <form :if={@view} phx-change="filter-board" phx-target={@myself} class="admin-actions">
        <AdminFields.field :for={{key, label} <- [{"category_ids", gettext("Категория")}, {"service_ids", gettext("Услуга")}]} name={key} type="select" id={"board-filter-" <> key} label={label} value={List.first(@extra_filters[key] || [])} options={[{gettext("Все"), ""} | @options[key]]} />
        <AdminFields.field name="day_type" id="board-day-type" type="select" label={gettext("Дни")} value={@extra_filters["day_type"]} options={[{gettext("Все дни"), ""}, {gettext("Будни"), "weekday"}, {gettext("Выходные"), "weekend"}]} />
        <AdminFields.field name="hours" id="board-hours" type="select" label={gettext("Местное время")} value={case List.first(@extra_filters["hours"] || []) do 0 -> "morning"; 12 -> "day"; 18 -> "evening"; _ -> "" end} options={[{gettext("Весь день"), ""}, {"00–12", "morning"}, {"12–18", "day"}, {"18–24", "evening"}]} />
        <AdminFields.field name="cash_kinds" id="board-cash-kinds" type="select" label={gettext("Движение денег")} value={List.first(@extra_filters["cash_kinds"] || [])} options={[{gettext("Все операции"), ""}, {gettext("Приход"), "charge"}, {gettext("Возврат"), "refund"}]} />
      </form>
      <RitmicaWeb.Disclosure.section :if={@view} id={@id <> "-settings"}>
        <:title>{gettext("Настройки доски")}</:title>
        <form :if={map_size(@view.board.presets) > 0} phx-change="preset" phx-target={@myself}>
          <AdminFields.field type="select" name="preset" label={gettext("Набор фильтров")} value={@view.preset} options={[{gettext("Без набора"), ""} | Enum.map(Map.keys(@view.board.presets) |> Enum.sort(), &{&1, &1})]} />
        </form>
        <form :if={@view.role != :viewer} phx-submit="save-preset" phx-target={@myself} class="admin-actions">
          <AdminFields.field name="name" id="board-preset-name" label={gettext("Название набора текущих фильтров")} required maxlength="100" />
          <RitmicaWeb.WorkplaceControls.button variant="outline">{gettext("Сохранить набор")}</RitmicaWeb.WorkplaceControls.button>
        </form>
        <form :if={@view.role == :owner && @recipients != []} phx-submit="share" phx-target={@myself} class="admin-actions">
          <AdminFields.field name="account" type="select" label={gettext("Сотрудник")} options={@recipients} />
          <AdminFields.field name="role" type="select" label={gettext("Доступ к доске")} options={[{gettext("Просмотр"), "viewer"}, {gettext("Редактирование"), "editor"}, {gettext("Закрыть доступ"), "remove"}]} />
          <RitmicaWeb.WorkplaceControls.button variant="outline">{gettext("Сохранить доступ")}</RitmicaWeb.WorkplaceControls.button>
        </form>
      </RitmicaWeb.Disclosure.section>
      <form :if={@view && @view.role != :viewer} phx-change="search" phx-target={@myself}>
        <AdminFields.field name="q" label={gettext("Поиск по названию, вопросу или номеру отчёта")} type="search" value={@query} maxlength="160" phx-debounce="300" />
      </form>
      <div :if={@view && @view.role != :viewer} class="admin-actions">
        <RitmicaWeb.WorkplaceControls.button :for={row <- @view.board.cards} :if={row["hidden"]} type="button" variant="outline"
          phx-click="hide" phx-target={@myself} phx-value-number={row["number"]}>{gettext("Вернуть")} · {CardSelection.card(row["number"]).name}</RitmicaWeb.WorkplaceControls.button>
      </div>
      <form :if={@view && @view.role != :viewer} class="admin-actions" phx-submit="add" phx-target={@myself}>
        <AdminFields.field id={@id <> "-number"} name="number" type="select" label={gettext("Отчёт")}
          options={for {name, number} <- CardSelection.available(@query,@view.board.cards), do: {"#{number}. #{name}", number}} />
        <RitmicaWeb.WorkplaceControls.button variant="outline">{gettext("Добавить отчёт")}</RitmicaWeb.WorkplaceControls.button>
      </form>
      <div :if={@view} id={@id <> "-cards"} phx-hook="DashboardOrder" phx-target={@myself} data-kind="cards" class="order-list report-board-grid">
        <SaladUI.Card.card :for={{row, result} <- @cards} id={"report-placement-#{row["number"]}"} class="order-card work-card admin-card admin-stack"
          data-width={row["width"]} data-enabled={to_string(@view.role != :viewer)} data-layout-item={row["number"]}>
          <% card = CardSelection.card(row["number"]) %>
          <header class="admin-heading"><h3>{card.number}. {card.name}</h3>
            <RitmicaWeb.OrderGrip.grip :if={@view.role != :viewer} label={gettext("Переместить %{name}", name: card.name)} data-layout-grip />
          </header>
          <p>{card.question}</p><small>{Values.date_range(@first, @last)}</small>
          <%= case result do %>
            <% {:ok, report} -> %>
              <p class="work-hint">
                <strong>{if row["filters"], do: gettext("Свои фильтры вместо фильтров страницы"), else: gettext("Фильтры страницы")}</strong>
                · {gettext("Локаций: %{count}", count: map_size(report.zones))}
                <span :if={row["filters"]}>
                  {Enum.map_join(Enum.filter(@branches, &Map.has_key?(report.zones, &1.id)), ", ", & &1.name)}
                </span>
              </p>
              <% ignored = ignored_filters(report) %>
              <p :if={ignored != []} class="work-hint">
                {gettext("Не применяются к показателю")} · {Enum.join(ignored, ", ")}
              </p>
              <p>{state_label(report.state)}</p>
              <dl class="report-breakdown"><div :for={total <- report.totals}>
                <dt>{series_label(total.series)}</dt><dd>{metric(total)} <small :if={total[:comparison_note]}>{total.comparison_note}</small></dd>
              </div></dl>
              <p :for={{currency, net} <- report[:net_cash] || %{}}>{gettext("Чистая касса")} · {metric(%{value: net, unit: currency, denominator: nil})}</p>
              <RitmicaWeb.Disclosure.section :if={report[:buckets] not in [nil, []]} id={"report-trend-#{card.number}"}>
                <:title>{gettext("Динамика за период")}</:title>
                <div :for={total <- report.totals} class="admin-stack">
                  <% points = for b <- report.buckets, v <- b.totals, v.series == total.series && v.unit == total.unit, do: {b.day, v} %>
                  <% maximum = Enum.reduce(points, 1, fn {_, v}, max_value -> max(abs(chart_value(v)), max_value) end) %>
                  <strong :if={points != []}>{series_label(total.series)} · {unit_label(total.unit)}</strong>
                  <div :for={{day, v} <- points} class="report-trend-row"><time datetime={day}>{Values.date_label(day)}</time><meter min="0" max={maximum} value={abs(chart_value(v))} aria-label={metric(v)}></meter><span>{metric(v)}</span></div>
                </div>
              </RitmicaWeb.Disclosure.section>
              <p class="work-hint">{card.method}</p>
              <RitmicaWeb.Disclosure.section id={"report-details-#{card.number}"}>
                <:title>{gettext("Детализация")}</:title>
                <p>{gettext("Предыдущий период")} · {Values.date_range(report.comparison.first, report.comparison.last)}</p>
                <p :for={total <- report.comparison.totals}>{series_label(total.series)} · {metric(total)} {total[:comparison_note]}</p>
                <p>{gettext("Часовые пояса")} · {Enum.join(Enum.uniq(Map.values(report.zones)), ", ")}</p>
                <p>{gettext("Обновлено")} · <time datetime={DateTime.to_iso8601(report.updated_at)}>{Values.local(report.updated_at, "Etc/UTC")} UTC</time></p>
                <p :if={report[:estimate]}>{gettext("Оценка")}</p>
                <p class="work-hint">{gettext("Строка — одно значение показателя на дату события по методике карточки. В Excel попадут итоги, сравнение, доступная динамика и все строки выбранного периода с применёнными фильтрами. Время в файле указано в UTC.")}</p>
                <ol><li :for={r <- Enum.take(report.rows, 100)}>{Values.local(r.at, report.zones[r[:branch_id]] || "Etc/UTC", "%d.%m.%Y")} · {series_label(r.series)} · {metric(r)}</li></ol>
                <p :if={length(report.rows) > 100}>{gettext("Первые 100 строк. Полная выборка доступна в Excel.")}</p>
              </RitmicaWeb.Disclosure.section>
              <RitmicaWeb.WorkplaceControls.button :if={report.state in [:available,:no_history,:small_sample,:immature_cohort,:no_paid_analogues]} type="button" variant="outline"
                phx-click="export" phx-target={@myself} phx-value-number={card.number}>{gettext("Подготовить Excel")}</RitmicaWeb.WorkplaceControls.button>
              <% file = @exports[{@board_id, card.number, report.filters}] %>
              <RitmicaWeb.WorkplaceControls.action_link :if={file} href={"/panel/companies/#{@org}/report-exports/#{file}"} target="_blank" rel="noopener" variant="outline">{gettext("Открыть файл Excel")}</RitmicaWeb.WorkplaceControls.action_link>
              <p :for={goal <- report.goals}>{gettext("Цель")} · {series_label(goal.goal["series"])} · {goal.goal["target"]} {unit_label(goal.goal["unit"])} · {if Map.has_key?(goal, :progress), do: "#{round(goal.progress * 100)}%", else: gettext("Нет сопоставимого значения за период цели")}</p>
              <RitmicaWeb.Disclosure.section :if={@view.role != :viewer && report.totals != []} id={"report-goals-#{card.number}"}>
                <:title>{gettext("Задать цель")}</:title>
                <form phx-submit="goal" phx-target={@myself} class="admin-stack">
                  <input type="hidden" name="number" value={card.number} />
                  <AdminFields.field name="series" id={"goal-series-#{card.number}"} type="select" label={gettext("Показатель")} options={Enum.map(report.totals, &{"#{series_label(&1.series)} · #{unit_label(&1.unit)}", Jason.encode!([&1.series, &1.unit])})} />
                  <AdminFields.field name="period" id={"goal-period-#{card.number}"} type="select" label={gettext("Период")} options={[{gettext("Месяц"), "month"}, {gettext("Квартал"), "quarter"}, {gettext("Год"), "year"}]} />
                  <AdminFields.field name="start" id={"goal-start-#{card.number}"} type="date" label={gettext("Первый день периода")} value={Date.beginning_of_month(@first)} required />
                  <AdminFields.field name="target" id={"goal-target-#{card.number}"} type="number" min="0.000001" step="any" label={gettext("Целевое значение в единицах показателя")} required />
                  <RitmicaWeb.WorkplaceControls.button variant="outline">{gettext("Сохранить цель")}</RitmicaWeb.WorkplaceControls.button>
                </form>
              </RitmicaWeb.Disclosure.section>
            <% {:error, :calculation_failed} -> %><p role="alert">{gettext("Не удалось рассчитать отчёт. Повторите запрос.")}</p>
            <% _ -> %><p>{gettext("Отчёт недоступен для текущего доступа или периода.")}</p>
          <% end %>
          <RitmicaWeb.Disclosure.section :if={@view.role != :viewer} id={"report-actions-#{card.number}"}>
            <:title>{gettext("Действия с карточкой")}</:title>
            <form class="admin-stack" phx-submit="configure" phx-target={@myself}>
              <input type="hidden" name="number" value={card.number} />
              <AdminFields.field id={"card-branch-#{card.number}"} name="branch" type="select" label={gettext("Локация")} value={List.first(get_in(row, ["filters", "branch_ids"]) || [])}
                options={[{gettext("Фильтры страницы"), ""} | AdminFields.options(@branches)]} />
              <AdminFields.field id={"card-width-#{card.number}"} name="width" type="select" label={gettext("Ширина")} value={row["width"]}
                options={[{"⅓", "1/3"}, {"½", "1/2"}, {"⅔", "2/3"}, {gettext("Полная"), "full"}]} />
              <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Сохранить")}</RitmicaWeb.WorkplaceControls.button>
            </form>
            <RitmicaWeb.WorkplaceControls.button variant="outline" phx-click="hide" phx-target={@myself} phx-value-number={card.number}>{gettext("Скрыть карточку")}</RitmicaWeb.WorkplaceControls.button>
            <RitmicaWeb.WorkplaceControls.button variant="outline" phx-click="remove" phx-target={@myself} phx-value-number={card.number}>{gettext("Убрать с доски")}</RitmicaWeb.WorkplaceControls.button>
          </RitmicaWeb.Disclosure.section>
        </SaladUI.Card.card>
      </div>
    </section>
    """
  end

  defp ignored_filters(report) do
    labels = %{
      "branch_ids" => gettext("Локация"),
      "service_ids" => gettext("Услуга"),
      "category_ids" => gettext("Категория"),
      "day_type" => gettext("Дни"),
      "hours" => gettext("Местное время"),
      "cash_kinds" => gettext("Движение денег")
    }

    for key <- Map.keys(report.filters) -- Map.keys(report.applied_filters),
        do: Map.fetch!(labels, key)
  end

  defp state_label(:available), do: gettext("Рассчитано")
  defp state_label(:small_sample), do: gettext("Мало данных для сравнения")
  defp state_label(:no_history), do: gettext("За этот период данных нет")
  defp state_label(:updating), do: gettext("Идёт расчёт")
  defp state_label(:source_disabled), do: gettext("Источник выключен")
  defp state_label(:immature_cohort), do: gettext("Период наблюдения ещё не завершён")
  defp state_label(:no_paid_analogues), do: gettext("Нет сопоставимых оплаченных визитов")
  defp state_label(:external_source_required), do: gettext("Требуется внешний источник")
  defp state_label(:not_applicable), do: gettext("Неприменимо к модели компании")
  defp state_label(:events_required), do: gettext("Требуется сбор событий")
  defp state_label(:method_pending), do: gettext("Методика ожидает согласования")
  defp state_label(_), do: gettext("Нет данных для расчёта")
  defp series_label("group_cancelled"), do: gettext("Отмены групповых записей")
  defp series_label("group_new_after_cancellation"), do: gettext("Новые записи после отмены")
  defp series_label("group_occupied"), do: gettext("Занято мест в группах")
  defp series_label("charge"), do: gettext("Приход")
  defp series_label("refund"), do: gettext("Возврат")
  defp series_label("delivered"), do: gettext("Стоимость оказанных услуг")
  defp series_label("visits"), do: gettext("Визиты")
  defp series_label("occupied"), do: gettext("Занято")
  defp series_label("certificate_charge"), do: gettext("Продажа сертификатов")
  defp series_label("certificate_obligation"), do: gettext("Остаток по сертификатам")
  defp series_label("attended"), do: gettext("Посещения")
  defp series_label("booked"), do: gettext("Бронирования")
  defp series_label("pass_visits"), do: gettext("Визиты по абонементу")
  defp series_label("discount"), do: gettext("Скидки")
  defp series_label("pass_share"), do: gettext("Доля абонементов")
  defp series_label("direct_spend"), do: gettext("Расходы на рекламу")
  defp series_label("returned"), do: gettext("Вернувшиеся клиенты")
  defp series_label("onsite"), do: gettext("На месте")
  defp series_label("online"), do: gettext("Онлайн")
  defp series_label(name), do: name
  defp unit_label("RUB"), do: gettext("коп.")
  defp unit_label("seats"), do: gettext("мест")
  defp unit_label("bookings"), do: gettext("записей")
  defp unit_label("customers"), do: gettext("клиентов")
  defp unit_label("minutes"), do: gettext("мин")
  defp unit_label("visits"), do: gettext("визитов")
  defp unit_label("seconds"), do: gettext("сек")
  defp unit_label("sessions"), do: gettext("занятий")
  defp unit_label("events"), do: gettext("событий")
  defp unit_label("ratio"), do: gettext("доля")
  defp unit_label(unit), do: unit

  defp chart_value(%{value: value, denominator: nil}), do: value
  defp chart_value(%{value: value, denominator: d}) when d > 0, do: value / d
  defp chart_value(_), do: 0

  defp metric(%{denominator: 0}), do: gettext("Доля неизвестна")
  defp metric(%{value: nil}), do: gettext("Значение неизвестно")

  defp metric(%{unit: unit, value: v, denominator: nil}) do
    case unit do
      <<a, b, c>> when a in ?A..?Z and b in ?A..?Z and c in ?A..?Z ->
        if(v < 0, do: "−", else: "") <> AdminFields.booking_price(round(abs(v)), unit)

      _ ->
        "#{v} #{unit_label(unit)}"
    end
  end

  defp metric(%{unit: unit, value: v, denominator: d}), do: "#{v} / #{d} #{unit_label(unit)}"
end
