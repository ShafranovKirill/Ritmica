defmodule RitmicaWeb.JournalComponents do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.JournalPaths
  alias RitmicaWeb.{GroupsLive, OperationsLive}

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

  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:day, Date, required: true)
  attr(:today, Date, required: true)
  attr(:params, :map, required: true)

  def operation_actions(assigns) do
    links =
      for {section, name} <- OperationsLive.sections(assigns.organization),
          section == :waitlist do
        {name, "list-checks",
         OperationsLive.from_journal(
           assigns.organization.id,
           section,
           assigns.branch,
           assigns.day,
           assigns.today,
           assigns.params
         )}
      end

    assigns = assign(assigns, :links, links)

    ~H"""
    <nav :if={@links != []} class="journal-operations" aria-label={gettext("Операции журнала")}>
      <.link :for={{name, _icon, path} <- @links} navigate={path} class="journal-control">{name}</.link>
    </nav>
    <div :if={@links != []} class="journal-operations-more">
      <SaladUI.Button.button type="button" variant="outline" class="journal-control"
        aria-controls="journal-operations-menu" {%{popovertarget: "journal-operations-menu"}}>
        {gettext("Ещё")}
      </SaladUI.Button.button>
      <SaladUI.Menu.menu id="journal-operations-menu" class="journal-action-menu" popover="auto"
        role="group" aria-label={gettext("Операции журнала")}>
        <SaladUI.Menu.menu_group class="journal-action-group">
          <.link :for={{name, icon, path} <- @links} navigate={path} class="journal-action">
            <.journal_icon name={icon} /> <span>{name}</span>
          </.link>
        </SaladUI.Menu.menu_group>
      </SaladUI.Menu.menu>
    </div>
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
      <% all_staff_path = journal_path(@organization_id, @branch_id, Map.drop(@params, ["staff", "performer"]) |> Map.put("view", "day")) %>
      <div class="journal-staff">
        <SaladUI.Button.button id="journal-staff-trigger" type="button" variant="outline" class="journal-control"
          data-tooltip={staff_name} aria-label={gettext("Выбор сотрудника: ") <> staff_name} aria-controls="journal-staff-filter"
          {%{popovertarget: "journal-staff-filter"}}>
          <.journal_icon :if={is_nil(@selected)} name="users-round" />
          <RitmicaWeb.StaffAvatar.avatar :if={@selected} name={staff_name} photo={@selected.thumbnail_data} />
          <span class="journal-staff-name"><span>{staff_name}</span>
            <small :if={@selected}>{RitmicaWeb.StaffScheduleDialog.label(@selected) || gettext("Без должности")}</small>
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

  def status_filter(assigns) do
    ~H"""
    <details id="journal-status-filter" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
      class="journal-pop journal-preferences">
      <summary class="journal-control journal-icon-control" aria-label={gettext("Дополнительные фильтры")} data-tooltip={gettext("Дополнительные фильтры")}>
        <.journal_icon name="settings-2" />
      </summary>
      <form class="journal-pop-panel journal-preferences-panel" phx-change="journal-statuses">
        <h2>{gettext("Дополнительные фильтры")}</h2>
        <input type="hidden" name="filter" value="statuses" />
        <fieldset class="journal-preference-statuses">
          <legend>{gettext("Статус")}</legend>
          <SaladUI.Label.label :for={status <- @statuses}>
            <RitmicaWeb.WorkplaceControls.checkbox name="statuses[]" value={status} checked={status in @selected_statuses} />
            <span>{status_label(status)}</span>
          </SaladUI.Label.label>
        </fieldset>
      </form>
    </details>
    """
  end

  attr(:org, :map, required: true)
  attr(:rows, :list, required: true)
  attr(:group_rows, :list, required: true)
  attr(:reservation_rows, :list, default: [])
  attr(:filtered?, :boolean, required: true)
  attr(:view, :string, required: true)
  attr(:organization_id, :integer, required: true)
  attr(:branch_id, :integer, required: true)
  attr(:time_zone, :string, required: true)
  attr(:params, :map, required: true)

  def results(assigns) do
    assigns =
      assign(
        assigns,
        :entries,
        standalone_rows(assigns.rows, assigns.group_rows) ++
          assigns.group_rows ++ assigns.reservation_rows
      )

    ~H"""
    <SaladUI.Card.card
      class="work-card work-journal-results"
      data-has-rows={@entries != [] && "true"}
      aria-label={gettext("Визиты")}
    >
      <.live_component :if={@entries != []} :let={page_rows} module={RitmicaWeb.TableCollection}
        id="journal-list-rows" rows={@entries}
        orders={[{"date", gettext("По дате"), &journal_time/1}, {"service", gettext("По услуге"), &journal_service/1}]}>
        <RitmicaWeb.DataTable.table class="work-table">
          <SaladUI.Table.table_header>
            <SaladUI.Table.table_row>
              <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Начало")}</SaladUI.Table.table_head>
              <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Клиент и услуга")}</SaladUI.Table.table_head>
              <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Исполнитель")}</SaladUI.Table.table_head>
              <SaladUI.Table.table_head {%{scope: "col"}}>{gettext("Статус")}</SaladUI.Table.table_head>
              <SaladUI.Table.table_head {%{scope: "col"}}><span class="work-sr-only">{gettext("Действия")}</span></SaladUI.Table.table_head>
            </SaladUI.Table.table_row>
          </SaladUI.Table.table_header>
          <SaladUI.Table.table_body>
            <%= for row <- page_rows do %>
            <SaladUI.Table.table_row :if={Map.has_key?(row, :reservation)}>
              <SaladUI.Table.table_cell class="work-row-time">
                {local(row.reservation.starts_at, @time_zone, if(@view == "week", do: "%d.%m %H:%M", else: "%H:%M"))}
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell>{row.service}</SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell>{row.trainer}</SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell>{gettext("Резерв без клиента")}</SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell>
                <.link :if={@org.role in [:owner, :admin]} class="work-button work-outline"
                  patch={journal_path(@organization_id, @branch_id, Map.merge(@params, %{"new" => "1", "reservation" => to_string(row.reservation.id)}))}>
                  {gettext("Назначить клиента")}
                </.link>
              </SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
            <SaladUI.Table.table_row :if={Map.has_key?(row, :booking)}>
              <SaladUI.Table.table_cell class="work-row-time">
                {local(
                  row.booking.starts_at,
                  @time_zone,
                  if(@view == "week", do: "%d.%m %H:%M", else: "%H:%M")
                )}
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell>
                <strong><RitmicaWeb.TableLinks.entity kind={:customer} org={@org} branch={row.customer.branch_id} id={if row.customer.card?, do: row.customer.id} label={row.customer.name} /></strong>
                <span class="work-row-service"><RitmicaWeb.TableLinks.entity kind={:service} org={@org} branch={@branch_id} id={row.booking.service_id} label={row.booking.terms["service_name"] || "—"} /></span>
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell class="work-row-performer"><RitmicaWeb.TableLinks.entity kind={:staff} org={@org} branch={@branch_id} id={row.performer.id} label={row.performer.name} /></SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell>
                <SaladUI.Badge.badge class="work-badge" data-status={row_status(row.booking)}>
                  {status_label(row_status(row.booking))}
                </SaladUI.Badge.badge>
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell class="work-row-action">
                <.link
                  id={"open-visit-#{row.booking.id}"}
                  class="work-button work-outline"
                  patch={visit_path(@organization_id, row.booking.id, Map.put(@params, "edit", "1"))}
                  aria-label={gettext("Открыть визит: %{row_customer_name}", row_customer_name: row.customer.name)}
                >
                  {gettext("К записи")}
                </.link>
              </SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
            <SaladUI.Table.table_row :if={Map.has_key?(row, :session) && !Map.has_key?(row, :booking)}>
              <SaladUI.Table.table_cell class="work-row-time">
                {local(
                  row.session.starts_at,
                  @time_zone,
                  if(@view == "week", do: "%d.%m %H:%M", else: "%H:%M")
                )}
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell>
                <strong><RitmicaWeb.TableLinks.entity kind={:service} org={@org} branch={@branch_id} id={row.session.service_id} label={row.service} /></strong><span class="work-row-service">{gettext("Групповое занятие")}</span>
              </SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell class="work-row-performer"><RitmicaWeb.TableLinks.entity kind={:staff} org={@org} branch={@branch_id} id={row.session.performer_id} label={row.trainer} /></SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell><SaladUI.Badge.badge class="work-badge">{group_status(row)}</SaladUI.Badge.badge></SaladUI.Table.table_cell>
              <SaladUI.Table.table_cell class="work-row-action">
                <.link
                  id={"open-group-#{row.session.id}"}
                  class="work-button work-outline"
                  navigate={
                    GroupsLive.from_journal(
                      @organization_id,
                      @branch_id,
                      row.session.id,
                      @params
                    )
                  }
                >
                  {gettext("Участники")} <span aria-hidden="true">›</span>
                </.link>
              </SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
            <% end %>
          </SaladUI.Table.table_body>
        </RitmicaWeb.DataTable.table>
      </.live_component>
      <div :if={@entries == []} class="work-empty" role="status">
        <strong>
          {if !@filtered?,
            do:
              if(@view == "week",
                do: gettext("На эту неделю визитов нет"),
                else: gettext("На этот день визитов нет")
              ),
            else: gettext("По выбранным фильтрам визитов нет")}
        </strong>
      </div>
    </SaladUI.Card.card>
    """
  end

  defp journal_time(%{reservation: r}), do: DateTime.to_unix(r.starts_at)
  defp journal_time(%{booking: b}), do: DateTime.to_unix(b.starts_at)
  defp journal_time(%{session: s}), do: DateTime.to_unix(s.starts_at)
  defp journal_service(%{booking: b}), do: String.downcase(b.terms["service_name"] || "")
  defp journal_service(%{service: name}), do: String.downcase(name || "")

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
    do: time |> DateTime.shift_zone!(zone) |> Calendar.strftime(format)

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
