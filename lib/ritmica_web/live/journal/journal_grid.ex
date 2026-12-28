defmodule RitmicaWeb.JournalGrid do
  @moduledoc "Общий календарь и шаблоны для JournalCalendar. Состояние страницы хранит WorkplaceLive."
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.JournalComponents
  import RitmicaWeb.JournalPaths, only: [journal_path: 3]
  alias RitmicaWeb.GroupNavigation

  attr(:windows_mode, :boolean, required: true)
  attr(:organization, :map, required: true)
  attr(:has_spaces, :boolean, required: true)
  attr(:pro_schedule, :boolean, required: true)

  def templates(assigns) do
    ~H"""
    <template
      :if={
        (@windows_mode && Ritmica.WindowAccess.can_open?(@organization)) ||
          (@pro_schedule && Ritmica.WindowAccess.can_edit?(@organization))
      }
      id="journal-manual-window-trigger"
    >
      <SaladUI.Button.button type="button" variant="outline" class="journal-manual-window-trigger">
      </SaladUI.Button.button>
    </template>
    <.list_templates has_spaces={@has_spaces} />
    <template id="journal-preview-trigger">
      <SaladUI.Button.button
        type="button"
        class="journal-preview-trigger"
        variant="outline"
        aria-haspopup="dialog"
        aria-expanded="false"
      >
        <svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
          <circle :for={x <- [3, 8, 13]} cx={x} cy="8" r="1.4" />
        </svg>
      </SaladUI.Button.button>
    </template>
    <template id="journal-booking-preview">
      <section class="booking-preview" popover="auto" role="dialog" aria-labelledby="journal-preview-title">
        <div class="booking-preview-heading">
          <strong id="journal-preview-title"></strong>
          <span data-preview="service"></span>
        </div>
        <div class="booking-preview-summary">
          <time data-preview="time"></time>
          <strong data-preview="status"></strong>
        </div>
        <dl class="booking-preview-info">
          <div>
            <dt>{gettext("Сотрудник")}</dt>
            <dd data-preview="performer"></dd>
          </div>
          <div :if={@has_spaces}>
            <dt>{gettext("Пространство")}</dt>
            <dd data-preview="room"></dd>
          </div>
          <div hidden>
            <dt>{gettext("К оплате")}</dt>
            <dd data-preview="due"></dd>
          </div>
        </dl>
        <div class="booking-preview-group" hidden>
          <strong data-preview="count"></strong>
          <ul></ul>
        </div>
        <div class="booking-preview-statuses" role="group" aria-label={gettext("Изменить статус визита")} hidden>
          <SaladUI.Button.button
            :for={
              {status, name} <- [
                {"waiting", gettext("Ожидание")},
                {"acknowledged", gettext("Подтвердил")},
                {"arrived", gettext("Пришёл")},
                {"no_show", gettext("Не пришёл")}
              ]
            }
            type="button"
            variant="outline"
            class="work-button work-outline"
            data-status={status}
            hidden
          >
            {name}
          </SaladUI.Button.button>
        </div>
        <form class="booking-preview-reason" hidden>
          <SaladUI.Label.label class="work-field">
            {gettext("Причина неявки")}<RitmicaWeb.WorkplaceControls.input name="reason" required maxlength="255" />
          </SaladUI.Label.label>
          <SaladUI.Button.button class="work-button work-primary">{gettext("Сохранить")}</SaladUI.Button.button>
        </form>
        <p class="booking-preview-message" role="status"></p>
      </section>
    </template>
    """
  end

  defp list_templates(assigns) do
    ~H"""
    <template id="journal-list-heading">
      <div class={["journal-list-heading", !@has_spaces && "without-room"]} aria-hidden="true">
        <span>{gettext("Время")}</span>
        <span>{gettext("Клиент или занятие")}</span>
        <span>{gettext("Сотрудник")}</span>
        <span :if={@has_spaces}>{gettext("Пространство")}</span>
        <span>{gettext("Статус / места")}</span>
      </div>
    </template>
    <template id="journal-list-row">
      <div class={["journal-list-entry", !@has_spaces && "without-room"]}>
        <span class="journal-list-time"><strong></strong><span></span></span>
        <span class="journal-list-details"><strong></strong><span></span></span>
        <span class="journal-list-person"></span>
        <span :if={@has_spaces} class="journal-list-room"></span>
        <SaladUI.Badge.badge class="work-badge journal-list-status"></SaladUI.Badge.badge>
        <.journal_icon name="chevron-down" />
      </div>
    </template>
    """
  end

  attr(:view, :string, required: true)
  attr(:has_calendar, :boolean, required: true)
  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:query, :map, required: true)
  attr(:day, Date, required: true)

  def week_navigation(assigns) do
    ~H"""
    <nav
      :if={@view == "week" && @has_calendar}
      class="journal-week-nav"
      aria-label={gettext("Переключение недели")}
    >
      <.link
        :for={
          {offset, label, icon} <- [
            {-7, gettext("Предыдущая неделя"), "‹"},
            {7, gettext("Следующая неделя"), "›"}
          ]
        }
        class="journal-week-arrow"
        patch={journal_path(@organization.id, @branch.id, Map.put(@query, "day", Date.add(@day, offset)))}
        aria-label={label}
        data-tooltip={label}
      >
        {icon}
      </.link>
    </nav>
    """
  end

  attr(:view, :string, required: true)
  attr(:branch, :map, required: true)
  attr(:day, Date, required: true)
  attr(:windows_mode, :boolean, required: true)
  attr(:calendar_data, :map, required: true)
  attr(:has_manual, :boolean, required: true)
  attr(:has_rows, :boolean, required: true)
  attr(:scale, :integer, required: true)
  attr(:color, :string, required: true)
  attr(:spaces, :list, required: true)
  attr(:statuses, :list, required: true)
  attr(:journal_result, :any, required: true)
  attr(:result_token, :any, required: true)
  attr(:selection, :list, required: true)

  def calendar(assigns) do
    ~H"""
    <% closed_day = @view == "day" && is_nil(Ritmica.Organizations.LocationDetails.hours_on(@branch, @day)) %>
    <p :if={closed_day} class="work-hint">{gettext("Локация закрыта в этот день")}</p>
    <p :if={@windows_mode && @calendar_data && !@calendar_data.editWindows} class="work-hint">
      {gettext("Расписание доступно только для просмотра.")}
    </p>
    <SaladUI.Card.card
      :if={
        @calendar_data &&
          (!closed_day || @calendar_data.events != [] || @has_manual ||
             (!@windows_mode && @calendar_data.workingWindows != [])) && (@view != "list" || @has_rows)
      }
      id="journal-calendar"
      phx-hook="JournalCalendar"
      phx-update="ignore"
      class="work-card journal-calendar work-client-region"
      data-now={@calendar_data.now}
      data-calendar={
        encode_calendar(
          @calendar_data,
          @scale,
          @color,
          @spaces,
          @statuses,
          saved_window(@journal_result, @result_token),
          @selection
        )
      }
      data-color={@color}
      aria-label={gettext("Календарь визитов")}
    >
      <ritmica-loading-watch>
        <RitmicaWeb.Loading.skeleton type={if @view == "list", do: :table, else: :calendar} />
      </ritmica-loading-watch>
    </SaladUI.Card.card>
    <p class="work-client-fallback-message work-hint" role="status">
      {gettext("Календарь не загрузился. Обновите страницу для повторной попытки.")}
    </p>
    """
  end

  # Keep the clock separate so closing a dialog doesn't invalidate the grid payload.
  defp encode_calendar(data, scale, color, spaces, statuses, saved, selection) do
    data
    |> Map.delete(:now)
    |> Map.merge(%{
      scale: scale,
      colorLegend: color_legend(color, spaces, statuses),
      savedWindow: saved,
      selectedWindows: Enum.map(selection, &Map.take(&1, [:person, :starts, :finish]))
    })
    |> Jason.encode!()
  end

  defp saved_window(%{time: time, day: day, person: person}, token),
    do: %{token: token, time: time, day: day, person: person}

  defp saved_window(_, _), do: nil

  defp color_legend("space", spaces, _) do
    for space <- spaces, do: %{space_id: space.id, spaceColor: space.color, room: space.name}
  end

  defp color_legend("status", _, statuses) do
    for status <- statuses, do: %{status: status, label: status_label(status)}
  end

  defp color_legend(_, _, _), do: []

  attr(:calendar_data, :map, required: true)
  attr(:windows_mode, :boolean, required: true)
  attr(:view, :string, required: true)
  attr(:personal_scope, :boolean, required: true)
  attr(:organization, :map, required: true)
  attr(:period_start, Date, required: true)
  attr(:branch, :map, required: true)
  attr(:pro_schedule, :boolean, required: true)
  attr(:query, :map, required: true)

  def menus(assigns) do
    ~H"""
    <section
      :if={@calendar_data && !@windows_mode && @view != "list"}
      id={"journal-slot-menu-#{@calendar_data.step}"}
      phx-update="ignore"
      class="journal-slot-menu"
      popover="auto"
      role="dialog"
      aria-label={gettext("Действия свободного времени")}
    >
      <strong data-slot-staff></strong>
      <span data-slot-time></span>
      <RitmicaWeb.SelectField.select
        id="journal-slot-time"
        name="slot-time"
        label={gettext("Время начала")}
        options={
          for minute <- 0..1439//@calendar_data.step,
              time = Calendar.strftime(Time.add(~T[00:00:00], minute, :minute), "%H:%M"),
              do: {time, time}
        }
      />
      <SaladUI.Button.button
        type="button"
        variant="outline"
        class="work-button work-outline"
        data-slot-action="break"
      >
        {gettext("Перерыв")}
      </SaladUI.Button.button>
      <SaladUI.Button.button type="button" class="work-button work-primary" data-slot-action="booking">
        {gettext("Запись")}
      </SaladUI.Button.button>
      <SaladUI.Button.button
        :if={!@personal_scope && GroupNavigation.can_schedule?(@organization)}
        id="journal-slot-new-group"
        type="button"
        variant="outline"
        class="work-button work-outline"
        data-slot-action="group-schedule"
      >
        {gettext("Групповое занятие")}
      </SaladUI.Button.button>
      <SaladUI.Button.button
        :if={GroupNavigation.can_create_schedule?(@organization, :personal)}
        id="journal-slot-new-personal"
        type="button"
        variant="outline"
        class="work-button work-outline"
        data-slot-action="personal-schedule"
      >
        {gettext("Персональное занятие")}
      </SaladUI.Button.button>
      <SaladUI.Button.button
        type="button"
        variant="outline"
        class="ritmica-dialog-close"
        aria-label={gettext("Закрыть")}
      >
        <span class="work-sr-only">{gettext("Закрыть")}</span>
      </SaladUI.Button.button>
    </section>
    <SaladUI.Menu.menu
      :if={@calendar_data && @view != "list" && @organization.role in [:owner, :admin]}
      id="journal-break-menu"
      class="journal-action-menu"
      popover="auto"
      role="group"
      aria-label={gettext("Перерыв")}
    >
      <div class="journal-break-menu-heading">
        <strong>{gettext("Перерыв")}</strong>
        <time data-break-interval></time>
      </div>
      <SaladUI.Button.button type="button" variant="outline" class="journal-action" data-cancel-break>
        <.journal_icon name="x" /> {gettext("Отменить перерыв")}
      </SaladUI.Button.button>
      <p data-break-error role="alert" hidden></p>
    </SaladUI.Menu.menu>
    <%= if @calendar_data && @view in ["day", "week"] do %>
      <%= for person <- @calendar_data.resources, person.extendedProps[:scheduleActions],
                date <- Date.range(@period_start, Date.add(@period_start, period_size(@view) - 1)) do %>
        <RitmicaWeb.SidebarStaff.journal_actions
          id={"journal-staff-#{person.id}-#{date}"}
          person={%{id: person.id, name: person.title}}
          org={@organization.id}
          branch={@branch}
          day={date}
          closure_path={
            if @pro_schedule && Ritmica.WindowAccess.can_edit?(@organization),
              do:
                journal_path(
                  @organization.id,
                  @branch.id,
                  Map.merge(@query, %{"day" => date, "window" => "1", "kind" => "closed", "staff_id" => person.id})
                )
          }
          target={"#sidebar-staff-#{@organization.id}-#{@branch.id}-actions"}
        />
      <% end %>
    <% end %>
    """
  end
end
