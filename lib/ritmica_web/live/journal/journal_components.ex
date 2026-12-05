defmodule RitmicaWeb.JournalComponents do
  @moduledoc false
  use Phoenix.Component

  import RitmicaWeb.JournalPaths
  alias RitmicaWeb.{GroupsLive, OperationsLive}

  @month_names ~w(января февраля марта апреля мая июня июля августа сентября октября ноября декабря)
  @weekday_names ~w(понедельник вторник среда четверг пятница суббота воскресенье)

  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:day, Date, required: true)
  attr(:today, Date, required: true)
  attr(:params, :map, required: true)

  def operation_actions(assigns) do
    links =
      for {section, name} <- OperationsLive.sections(assigns.organization),
          section in [:waitlist, :windows] do
        {name,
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
    <nav :if={@links != []} class="journal-operations" aria-label="Операции журнала">
      <.link :for={{name, path} <- @links} navigate={path} class="journal-control">{name}</.link>
    </nav>
    <details :if={@links != []} class="journal-pop journal-operations-more">
      <summary class="journal-control">Ещё</summary>
      <div class="journal-pop-panel">
        <.link :for={{name, path} <- @links} navigate={path}>{name}</.link>
      </div>
    </details>
    """
  end

  attr(:params, :map, required: true)
  attr(:day, :any, required: true)
  attr(:view, :string, required: true)
  attr(:selected_staff, :list, required: true)

  def date_filter(assigns) do
    ~H"""
    <details class="journal-pop journal-date">
      <summary class="journal-control" data-tooltip="Выбрать дату" aria-label={period_label(@view, @day)}>
        <span class="journal-date-full">{period_label(@view, @day)}</span>
        <span class="journal-date-short">{compact_period_label(@view, @day)}</span>
      </summary>
      <form class="journal-pop-panel" phx-submit="journal-filters">
        <input
          :for={{k, v} <- Map.drop(@params, ["day", "staff", "performer"])}
          type="hidden"
          name={k}
          value={v}
        />
        <input :for={id <- @selected_staff} type="hidden" name="staff[]" value={id} />
        <label class="work-field">
          <span>Дата</span> <input type="date" name="day" value={@day} required />
        </label>
        <SaladUI.Button.button class="work-button work-primary">Перейти</SaladUI.Button.button>
      </form>
    </details>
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
            nil -> "Сотрудник"
            person -> person.name
          end

        [] ->
          "Все сотрудники"

        ids ->
          "Сотрудники · #{length(ids)}"
      end %>
    <div class="journal-staff-picker">
      <% all_staff_path = journal_path(@organization_id, @branch_id, Map.drop(@params, ["staff", "performer"]) |> Map.put("view", "day")) %>
      <details id="journal-staff-filter" class="journal-pop journal-staff">
        <summary
          class={["journal-control", @selected_staff != [] && "is-selected"]}
          data-tooltip={staff_name}
          aria-label={"Выбор сотрудника · " <> staff_name}
        >
          <.journal_icon :if={length(@selected_staff) != 1} name="users-round" />
          <b :if={length(@selected_staff) == 1} class="journal-staff-badge" aria-hidden="true">{RitmicaWeb.AdminFields.initials(staff_name)}</b>
          <span class="journal-staff-name">
            <span>{staff_name}</span>
            <small :if={@selected}>{RitmicaWeb.StaffScheduleDialog.label(@selected) || "Без должности"}</small>
          </span>
          <.journal_icon :if={@selected_staff == []} name="chevron-down" />
        </summary>
        <nav class="journal-pop-panel" aria-label="Выбор сотрудника">
          <.link
            patch={all_staff_path}
            aria-current={if @selected_staff == [], do: "true"}
          >
            Все сотрудники
          </.link>
          <.link
            :for={person <- @performers}
            patch={toggle_staff_path(@organization_id, @branch_id, @params, @selected_staff, person.id)}
            aria-current={if person.id in @selected_staff, do: "true"}
          >
            <span aria-hidden="true">{if person.id in @selected_staff, do: "✓"}</span>
            {person.name}
          </.link>
        </nav>
      </details>
      <.link :if={@selected_staff != []} patch={all_staff_path} class="journal-clear-staff"
        aria-label="Сбросить выбор сотрудников" data-tooltip="Все сотрудники">×</.link>
    </div>
    """
  end

  attr(:statuses, :list, required: true)
  attr(:selected_statuses, :list, required: true)

  def status_filter(assigns) do
    ~H"""
    <details id="journal-status-filter" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")} class="journal-pop journal-settings">
      <summary class="journal-control journal-icon-control" aria-label="Дополнительные фильтры" data-tooltip="Дополнительные фильтры">
        <.journal_icon name="settings-2" />
      </summary>
      <form class="journal-pop-panel" phx-change="journal-statuses">
        <input type="hidden" name="filter" value="statuses" />
        <label :for={status <- @statuses} class="journal-staff-option">
          <input type="checkbox" name="statuses[]" value={status} checked={status in @selected_statuses} />
          {status_label(status)}
        </label>
      </form>
    </details>
    """
  end

  attr(:rows, :list, required: true)
  attr(:group_rows, :list, required: true)
  attr(:filtered?, :boolean, required: true)
  attr(:view, :string, required: true)
  attr(:organization_id, :integer, required: true)
  attr(:branch_id, :integer, required: true)
  attr(:time_zone, :string, required: true)
  attr(:params, :map, required: true)

  def results(assigns) do
    ~H"""
    <SaladUI.Card.card
      class="work-card work-journal-results"
      data-has-rows={(@rows != [] || @group_rows != []) && "true"}
      aria-label="Визиты"
    >
      <SaladUI.Table.table class="work-table">
        <thead>
          <tr>
            <th scope="col">Начало</th>
            <th scope="col">Клиент и услуга</th>
            <th scope="col">Исполнитель</th>
            <th scope="col">Статус</th>
            <th scope="col"><span class="work-sr-only">Действия</span></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- standalone_rows(@rows, @group_rows)}>
            <td class="work-row-time">
              {local(
                row.booking.starts_at,
                @time_zone,
                if(@view == "week", do: "%d.%m %H:%M", else: "%H:%M")
              )}
            </td>
            <td>
              <strong>{row.customer.name}</strong>
              <span class="work-row-service">{row.booking.terms["service_name"]}</span>
            </td>
            <td class="work-row-performer">{row.performer.name}</td>
            <td>
              <SaladUI.Badge.badge class="work-badge" data-status={row_status(row.booking)}>
                {status_label(row_status(row.booking))}
              </SaladUI.Badge.badge>
            </td>
            <td class="work-row-action">
              <.link
                id={"open-visit-#{row.booking.id}"}
                class="work-button work-outline"
                patch={visit_path(@organization_id, row.booking.id, @params)}
                aria-label={"Открыть визит: #{row.customer.name}"}
              >
                Открыть <span aria-hidden="true">›</span>
              </.link>
            </td>
          </tr>
          <tr :for={row <- @group_rows}>
            <td class="work-row-time">
              {local(
                row.session.starts_at,
                @time_zone,
                if(@view == "week", do: "%d.%m %H:%M", else: "%H:%M")
              )}
            </td>
            <td>
              <strong>{row.service}</strong><span class="work-row-service">Групповое занятие</span>
            </td>
            <td class="work-row-performer">{row.trainer}</td>
            <td><SaladUI.Badge.badge class="work-badge">{group_status(row)}</SaladUI.Badge.badge></td>
            <td class="work-row-action">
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
                Участники <span aria-hidden="true">›</span>
              </.link>
            </td>
          </tr>
        </tbody>
      </SaladUI.Table.table>
      <div :if={@rows == [] && @group_rows == []} class="work-empty" role="status">
        <strong>
          {if !@filtered?,
            do:
              if(@view == "week",
                do: "На эту неделю визитов нет",
                else: "На этот день визитов нет"
              ),
            else: "По выбранным фильтрам визитов нет"}
        </strong>
      </div>
    </SaladUI.Card.card>
    """
  end

  def staff_view(_, "list"), do: "list"
  def staff_view([_], "day"), do: "day"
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
    do: "Отменено"

  def group_status(%{session: session, remaining: remaining}),
    do: "#{session.capacity - remaining} / #{session.capacity} мест"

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

  def status_label(:waiting), do: "Ожидается"
  def status_label(:acknowledged), do: "Подтвердил"
  def status_label(:arrived), do: "Пришёл"
  def status_label(:payment_hold), do: "Ожидает оплаты"
  def status_label(:confirmed), do: "Подтверждён"
  def status_label(:completed), do: "Завершён"
  def status_label(:cancelled), do: "Отменён"
  def status_label(:no_show), do: "Неявка"
  def status_label(:rescheduled), do: "Перенесён"

  defp toggle_staff_path(org, branch, params, selected, id) do
    staff = if id in selected, do: List.delete(selected, id), else: selected ++ [id]
    query = params |> Map.delete("performer") |> Map.put("staff", Enum.join(staff, ","))
    journal_path(org, branch, Map.put(query, "view", staff_view(staff, nil)))
  end

  defp period_label("week", day) do
    first = period_start("week", day)
    last = Date.add(first, 6)
    from = if first.month == last.month, do: first.day, else: date_caption(first)
    "#{from} – #{date_caption(last)}"
  end

  defp period_label(_, day),
    do: "#{date_caption(day)}, #{Enum.at(@weekday_names, Date.day_of_week(day) - 1)}"

  defp date_caption(day), do: "#{day.day} #{Enum.at(@month_names, day.month - 1)}"

  defp compact_period_label("week", day) do
    first = period_start("week", day)
    "#{Calendar.strftime(first, "%d.%m")}–#{Calendar.strftime(Date.add(first, 6), "%d.%m")}"
  end

  defp compact_period_label(_, day), do: Calendar.strftime(day, "%d.%m")
end
