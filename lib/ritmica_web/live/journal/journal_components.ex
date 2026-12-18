defmodule RitmicaWeb.JournalComponents do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.JournalPaths

  defp localized_month_names(),
    do: [
      gettext("января"),
      gettext("февраля"),
      gettext("марта"),
      gettext("апреля"),
      gettext("мая"),
      gettext("июня"),
      gettext("июля"),
      gettext("августа"),
      gettext("сентября"),
      gettext("октября"),
      gettext("ноября"),
      gettext("декабря")
    ]

  defp localized_weekday_names(),
    do: [
      gettext("понедельник"),
      gettext("вторник"),
      gettext("среда"),
      gettext("четверг"),
      gettext("пятница"),
      gettext("суббота"),
      gettext("воскресенье")
    ]

  attr(:day, Date, required: true)
  attr(:today, Date, required: true)
  attr(:view, :string, required: true)
  attr(:path, :any, required: true)
  attr(:performer, :boolean, default: false)

  def date_navigation(assigns) do
    step = period_size(assigns.view)
    assigns = assign(assigns, :step, step)

    ~H"""
    <nav class="journal-days" aria-label={gettext("Выбор периода")}>
      <div class="schedule-date-picker">
        <.link class="journal-control journal-icon-control"
          aria-label={cond do
            @performer -> gettext("Вчера")
            @view == "week" -> gettext("Предыдущая неделя")
            true -> gettext("Предыдущий день")
          end}
          patch={@path.(Date.add(@day, -@step))}>
          <.journal_icon name="chevron-down" />
        </.link>
        <.date_filter path={@path.(@day)} day={@day} view={@view} />
        <.link class="journal-control journal-icon-control"
          aria-label={cond do
            @performer -> gettext("Завтра")
            @view == "week" -> gettext("Следующая неделя")
            true -> gettext("Следующий день")
          end}
          patch={@path.(Date.add(@day, @step))}>
          <.journal_icon name="chevron-down" />
        </.link>
      </div>
      <.link :if={period_start(@view, @day) != period_start(@view, @today)}
        data-journal-today="true" class="journal-control" patch={@path.(@today)}>
        {gettext("Сегодня")}
      </.link>
    </nav>
    """
  end

  attr(:path, :string, required: true)
  attr(:day, :any, required: true)
  attr(:view, :string, required: true)

  def date_filter(assigns) do
    ~H"""
    <div class="journal-date">
      <SaladUI.Button.button type="button" variant="outline" id="journal-date-trigger" class="journal-control"
        data-tooltip={gettext("Выбрать дату")} aria-label={period_label(@view, @day)}
        aria-controls="journal-date-calendar" {%{popovertarget: "journal-date-calendar"}}>
        <span class="journal-date-full">{period_label(@view, @day)}</span>
        <span class="journal-date-short">{compact_period_label(@view, @day)}</span>
      </SaladUI.Button.button>
      <SaladUI.Menu.menu id="journal-date-calendar" popover="auto" class="journal-action-menu" role="group"
        aria-label={gettext("Выбрать дату")} phx-hook="JournalDateCalendar">
        <ritmica-calendar data-journal={@path} data-day={@day} data-week-start={if @view == "week", do: period_start("week", @day)}></ritmica-calendar>
      </SaladUI.Menu.menu>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:field, :string, required: true)
  attr(:all, :string, required: true)
  attr(:selected, :list, required: true)
  attr(:items, :list, required: true)

  def filter_menu(assigns) do
    ~H"""
    <SaladUI.Menu.menu id={@id} class="journal-action-menu journal-filter-menu" popover="auto" role="group"
      aria-label={@all} phx-hook="JournalFilterMenu" data-applied={Enum.join(@selected, ",")}>
      <form phx-submit="apply-journal-filter">
        <input type="hidden" name="field" value={@field} />
        <SaladUI.Label.label class="journal-action">
          <RitmicaWeb.WorkplaceControls.checkbox name="all" value="all" checked={@selected == []} /> {@all}
        </SaladUI.Label.label>
        <div class="journal-filter-options">
          <SaladUI.Label.label :for={item <- @items} class="journal-action">
            <RitmicaWeb.WorkplaceControls.checkbox name="ids[]" value={to_string(item.id)} checked={item.id in @selected} />
            <RitmicaWeb.StaffAvatar.avatar :if={@field == "staff"} name={item.name} photo={item.thumbnail_data} />
            {item.name}
          </SaladUI.Label.label>
        </div>
        <SaladUI.Button.button type="submit" class="work-button work-primary">{gettext("Применить")}</SaladUI.Button.button>
      </form>
    </SaladUI.Menu.menu>
    """
  end

  attr(:performers, :list, required: true)
  attr(:selected_staff, :list, required: true)
  attr(:organization_id, :integer, required: true)
  attr(:branch_id, :integer, required: true)
  attr(:params, :map, required: true)

  def staff_filter(assigns) do
    selected =
      case assigns.selected_staff do
        [id] -> Enum.find(assigns.performers, &(&1.id == id))
        _ -> nil
      end

    assigns = assign(assigns, :selected, selected)

    ~H"""
    <% staff_name =
      case @selected_staff do
        [id] ->
          case Enum.find(@performers, &(&1.id == id)) do
            nil -> gettext("Сотрудник")
            person -> person.name
          end

        [] ->
          gettext("Все сотрудники")

        ids ->
          gettext("Сотрудники (%{count})", count: length(ids))
      end %>
    <div class={["journal-staff-picker", @selected_staff != [] && "is-selected"]}>
      <% all_staff_path = journal_path(@organization_id, @branch_id, Map.drop(@params, ["staff", "performer"]) |> Map.put("view", staff_view([], @params["view"]))) %>
      <div class="journal-staff">
        <SaladUI.Button.button id="journal-staff-trigger" type="button" variant="outline" class="journal-control"
          data-tooltip={staff_name} aria-label={gettext("Выбор сотрудника: ") <> staff_name} aria-controls="journal-staff-filter"
          {%{popovertarget: "journal-staff-filter"}}>
          <.journal_icon :if={is_nil(@selected)} name="users-round" />
          <RitmicaWeb.StaffAvatar.avatar :if={@selected} name={staff_name} photo={@selected.thumbnail_data} />
          <span class="journal-staff-name"><span>{staff_name}</span>
            <small :if={@selected}>{RitmicaWeb.Values.staff_position(@selected) || gettext("Без должности")}</small>
          </span>
          <.journal_icon :if={@selected_staff == []} name="chevron-down" />
        </SaladUI.Button.button>
        <.filter_menu id="journal-staff-filter" field="staff" all={gettext("Все сотрудники")} selected={@selected_staff} items={@performers} />
      </div>
      <.link :if={@selected_staff != []} patch={all_staff_path} class="journal-clear-staff"
        aria-label={gettext("Сбросить выбор сотрудников")} data-tooltip={gettext("Все сотрудники")}>
        <.journal_icon name="x" />
      </.link>
    </div>
    """
  end

  attr(:statuses, :list, required: true)
  attr(:selected_statuses, :list, required: true)

  attr(:spaces, :list, required: true)
  attr(:selected_spaces, :list, required: true)
  attr(:calendar, :map, required: true)

  def status_filter(assigns) do
    ~H"""
    <details id="journal-status-filter" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
      class="journal-pop journal-preferences">
      <summary class="journal-control journal-icon-control" aria-label={gettext("Дополнительные фильтры")} data-tooltip={gettext("Дополнительные фильтры")}>
        <.journal_icon name="settings-2" />
      </summary>
      <div class="journal-pop-panel journal-preferences-panel">
        <h2>{gettext("Дополнительные фильтры")}</h2>
        <form phx-change="journal-statuses">
          <input type="hidden" name="filter" value="statuses" />
          <RitmicaWeb.Disclosure.section id="journal-status-options" trigger_class="journal-status-trigger">
            <:title>
              <span>{gettext("Статусы")}</span>
              <span class="journal-status-selection">
                {cond do
                  @selected_statuses == @statuses -> gettext("Все")
                  @selected_statuses == [] -> gettext("Не выбраны")
                  length(@selected_statuses) == 1 -> status_label(hd(@selected_statuses))
                  true -> gettext("Выбрано: %{count}", count: length(@selected_statuses))
                end}
              </span>
            </:title>
            <fieldset class="journal-preference-statuses">
              <legend class="work-sr-only">{gettext("Статусы")}</legend>
              <SaladUI.Label.label :for={status <- @statuses}>
                <RitmicaWeb.WorkplaceControls.checkbox name="statuses[]" value={status} checked={status in @selected_statuses} />
                <span>{status_label(status)}</span>
              </SaladUI.Label.label>
            </fieldset>
          </RitmicaWeb.Disclosure.section>
        </form>
        <RitmicaWeb.Disclosure.section :if={length(@spaces) > 1 || @selected_spaces != []}
          id="journal-space-filter" trigger_class="journal-status-trigger">
          <:title>
            <span>{gettext("Пространства")}</span>
            <span class="journal-status-selection">
              {if @selected_spaces == [], do: gettext("Все"), else: gettext("Выбрано: %{count}", count: length(@selected_spaces))}
            </span>
          </:title>
          <form phx-change="apply-journal-filter">
            <input type="hidden" name="field" value="spaces" />
            <fieldset class="journal-preference-statuses">
              <legend class="work-sr-only">{gettext("Пространства")}</legend>
              <SaladUI.Label.label :for={space <- @spaces}>
                <RitmicaWeb.WorkplaceControls.checkbox name="ids[]" value={to_string(space.id)} checked={space.id in @selected_spaces} />
                <span>{space.name}</span>
              </SaladUI.Label.label>
            </fieldset>
            <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline"
              phx-click="apply-journal-filter" phx-value-field="spaces" phx-value-all="all" disabled={@selected_spaces == []}>
              {gettext("Сбросить")}
            </SaladUI.Button.button>
          </form>
        </RitmicaWeb.Disclosure.section>
        <form :if={@calendar && @calendar.spacesMode && length(@calendar.resources) > 1} phx-change="mobile-space" class="journal-mobile-space">
          <RitmicaWeb.FilterBar.select id="journal-mobile-space" name="mobile_space" label={gettext("На экране")}
            options={for r <- @calendar.resources, do: {r.title, r.id}} value={@calendar.mobileSpaceId} />
        </form>
      </div>
    </details>
    """
  end

  def staff_view(_, "list"), do: "list"
  def staff_view([_], _), do: "week"
  def staff_view(_, _), do: "day"

  def period_start("week", day), do: Date.beginning_of_week(day)
  def period_start(_, day), do: day

  def period_size("week"), do: 7
  def period_size(_), do: 1

  def standalone_rows(rows, groups) do
    session_ids = MapSet.new(groups, & &1.session.id)
    Enum.reject(rows, &MapSet.member?(session_ids, &1.booking.session_id))
  end

  def group_status(%{session: %{cancelled_at: timestamp}}) when not is_nil(timestamp),
    do: gettext("Отменено")

  def group_status(%{session: session, remaining: remaining}),
    do:
      gettext("%{value1} / %{session_capacity} мест",
        value1: session.capacity - remaining,
        session_capacity: session.capacity
      )

  def local(time, zone, format),
    do: RitmicaWeb.Values.local(time, zone, format)

  def journal_icon(assigns) do
    ~H"""
    <svg width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <use href={"/work-assets/vendor/lucide.svg#" <> @name} />
    </svg>
    """
  end

  def row_status(%{payment_hold: true}), do: :payment_hold
  def row_status(%{status: :confirmed, attendance: attendance}), do: attendance
  def row_status(%{status: status}), do: status

  def status_label(:waiting), do: gettext("Ожидается")
  def status_label(:acknowledged), do: gettext("Подтвердил")
  def status_label(:arrived), do: gettext("Пришёл")
  def status_label(:payment_hold), do: gettext("Ожидает оплаты")
  def status_label(:confirmed), do: gettext("Подтверждён")
  def status_label(:completed), do: gettext("Завершён")
  def status_label(:cancelled), do: gettext("Отменён")
  def status_label(:no_show), do: gettext("Неявка")
  def status_label(:rescheduled), do: gettext("Перенесён")

  defp period_label("week", day) do
    first = period_start("week", day)
    last = Date.add(first, 6)
    from = if first.month == last.month, do: first.day, else: date_caption(first)
    "#{from} – #{date_caption(last)}"
  end

  defp period_label(_, day),
    do: "#{date_caption(day)}, #{Enum.at(localized_weekday_names(), Date.day_of_week(day) - 1)}"

  def window_date_label(day) do
    weekday = Enum.at(localized_weekday_names(), Date.day_of_week(day) - 1)
    "#{date_caption(day)} #{day.year}, #{weekday}"
  end

  def window_selection_label(item) do
    window_interval_label(
      NaiveDateTime.from_iso8601!(item.starts),
      NaiveDateTime.from_iso8601!(item.finish)
    )
  end

  def window_interval_label(from, finish) do
    start_label = window_date_label(from) <> " · " <> Calendar.strftime(from, "%H:%M")
    finish_time = Calendar.strftime(finish, "%H:%M")

    if Date.compare(from, finish) == :eq do
      start_label <> "–" <> finish_time
    else
      start_label <> " — " <> window_date_label(finish) <> " · " <> finish_time
    end
  end

  defp date_caption(day), do: "#{day.day} #{Enum.at(localized_month_names(), day.month - 1)}"

  defp compact_period_label("week", day) do
    first = period_start("week", day)
    "#{Calendar.strftime(first, "%d.%m")}–#{Calendar.strftime(Date.add(first, 6), "%d.%m")}"
  end

  defp compact_period_label(_, day), do: Calendar.strftime(day, "%d.%m")
end
