defmodule RitmicaWeb.JournalHeader do
  @moduledoc "Общая шапка журнала. Страница подставляет инструменты активного режима."
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.JournalComponents
  import RitmicaWeb.JournalPaths, only: [journal_path: 3]
  alias RitmicaWeb.OperationsLive

  slot(:actions, required: true)
  slot(:tools, required: true)
  slot(:inner_block, required: true)

  def topline(assigns) do
    ~H"""
    <header class="journal-topline" aria-label={gettext("Управление расписанием")}>
      <RitmicaWeb.WorkplaceSidebar.rail_toggle />
      {render_slot(@inner_block)}
      <div class="journal-topline-end">
        {render_slot(@actions)}
        <div class="journal-header-icons">
          <span id="branch-panel-header"></span>
          {render_slot(@tools)}
        </div>
      </div>
    </header>
    """
  end

  attr(:pro_schedule, :boolean, required: true)
  attr(:windows_mode, :boolean, required: true)
  attr(:window_selection, :list, required: true)
  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:query, :map, required: true)
  attr(:view, :string, required: true)

  def tabs(assigns) do
    ~H"""
    <nav
      :if={RitmicaWeb.JournalPaths.windows_enabled?() && !@pro_schedule}
      class="journal-modes"
      aria-label={gettext("Режим расписания")}
    >
      <SaladUI.ToggleGroup.toggle_group
        class="schedule-segments"
        value={if @windows_mode, do: "windows", else: "bookings"}
      >
        <.link
          class="journal-mode"
          aria-current={if !@windows_mode, do: "page"}
          data-confirm={if @window_selection != [], do: gettext("Отбросить выбранные окна и перейти к записям?")}
          patch={
            journal_path(
              @organization.id,
              @branch.id,
              @query
              |> Map.put("view", @query["return_view"] || @view)
              |> Map.drop(~w(mode return_view window_form))
            )
          }
        >
          {gettext("Записи")}
        </.link>
        <.link
          class="journal-mode"
          aria-current={if @windows_mode, do: "page"}
          patch={
            journal_path(
              @organization.id,
              @branch.id,
              Map.merge(@query, %{"mode" => "windows", "return_view" => @query["return_view"] || @view})
            )
          }
        >
          {gettext("Окна")}
        </.link>
      </SaladUI.ToggleGroup.toggle_group>
    </nav>
    """
  end

  attr(:personal_scope, :boolean, required: true)
  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:query, :map, required: true)
  attr(:day, Date, required: true)
  attr(:view, :string, required: true)
  attr(:performers, :list, required: true)
  attr(:selected_staff, :list, required: true)
  attr(:windows_mode, :boolean, required: true)
  attr(:today, Date, required: true)

  def navigation(assigns) do
    ~H"""
    <h1
      class={if @personal_scope, do: "journal-personal-title", else: "work-sr-only"}
      id="journal-heading"
      tabindex="-1"
    >
      {if @personal_scope, do: gettext("Персональные записи"), else: gettext("Расписание")}
    </h1>
    <nav class="journal-days" aria-label={gettext("Выбор периода")}>
      <span class="journal-arrows">
        <.link
          class="journal-control journal-icon-control"
          aria-label={
            if @organization.role == :performer, do: gettext("Вчера"), else: gettext("Предыдущий период")
          }
          patch={
            journal_path(
              @organization.id,
              @branch.id,
              Map.put(@query, "day", Date.add(@day, -period_size(@view)))
            )
          }
        >
          ‹
        </.link>
        <.link
          class="journal-control journal-icon-control"
          aria-label={
            if @organization.role == :performer, do: gettext("Завтра"), else: gettext("Следующий период")
          }
          patch={
            journal_path(
              @organization.id,
              @branch.id,
              Map.put(@query, "day", Date.add(@day, period_size(@view)))
            )
          }
        >
          ›
        </.link>
      </span>
    </nav>
    <.date_filter path={journal_path(@organization.id, @branch.id, @query)} day={@day} view={@view} />
    <.staff_filter
      :if={@performers != [] && !Ritmica.Permissions.own_only?(@organization)}
      performers={@performers}
      selected_staff={@selected_staff}
      organization_id={@organization.id}
      branch_id={@branch.id}
      params={@query}
    />
    <div :if={!@windows_mode && @organization.role in [:owner, :admin]} class="journal-space-tools">
      <.link
        data-journal-today="true"
        class="journal-control"
        patch={journal_path(@organization.id, @branch.id, Map.put(@query, "day", @today))}
      >
        {gettext("Сегодня")}
      </.link>
    </div>
    """
  end

  attr(:windows_mode, :boolean, required: true)
  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:query, :map, required: true)

  def new_booking(assigns) do
    ~H"""
    <SaladUI.Button.button
      :if={!@windows_mode && Ritmica.Permissions.available?(@organization, :book)}
      id="journal-new-booking"
      type="button"
      data-new-booking
      class="work-button work-primary"
      phx-click={
        Phoenix.LiveView.JS.patch(journal_path(@organization.id, @branch.id, Map.put(@query, "new", "1")))
      }
    >
      <.journal_icon name="plus" /> {gettext("Добавить запись")}
    </SaladUI.Button.button>
    """
  end

  attr(:windows_mode, :boolean, required: true)
  attr(:organization, :map, required: true)
  attr(:spaces_mode, :boolean, required: true)
  attr(:branch, :map, required: true)
  attr(:query, :map, required: true)
  attr(:selected_staff, :list, required: true)
  attr(:view, :string, required: true)
  attr(:has_calendar, :boolean, required: true)
  attr(:color, :string, required: true)
  attr(:scale, :integer, required: true)
  slot(:inner_block, required: true)

  def settings(assigns) do
    ~H"""
    <details class="journal-pop journal-settings journal-preferences">
      <summary
        class="journal-control journal-icon-control"
        aria-label={gettext("Настройки расписания")}
        data-tooltip={gettext("Настройки расписания")}
      >
        <.journal_icon name="settings" />
      </summary>
      <div class="journal-pop-panel journal-preferences-panel">
        <h2>{gettext("Настройки расписания")}</h2>
        <div :if={!@windows_mode && @organization.role in [:owner, :admin]} class="journal-preference-section">
          <p>{gettext("Колонки")}</p>
          <nav class="journal-preference-choices journal-grouping" aria-label={gettext("Группировка журнала")}>
            <.link
              :for={
                {key, label} <- [{"staff", gettext("По сотрудникам")}, {"spaces", gettext("По пространствам")}]
              }
              aria-current={if @spaces_mode == (key == "spaces"), do: "page"}
              patch={
                journal_path(
                  @organization.id,
                  @branch.id,
                  @query |> Map.put("grouping", if(key == "spaces", do: key)) |> Map.put("view", "day")
                )
              }
            >
              {label}
            </.link>
          </nav>
        </div>
        <div
          :if={@organization.role != :performer && !@spaces_mode && !@windows_mode}
          class="journal-preference-section"
        >
          <p>{gettext("Вид расписания")}</p>
          <nav aria-label={gettext("Вид расписания")} class="journal-preference-choices">
            <.link
              :for={{name, label} <- [{staff_view(@selected_staff, nil), gettext("Журнал")}, {"list", gettext("Список")}]}
              patch={journal_path(@organization.id, @branch.id, Map.put(@query, "view", name))}
              aria-current={if @view == name, do: "page"}
            >
              {label}
            </.link>
          </nav>
        </div>
        <div :if={@has_calendar && @view != "list"} class="journal-preference-section">
          <form id="journal-color-form" phx-change="journal-color" class="journal-color-field">
            <RitmicaWeb.SelectField.select
              id="journal-color"
              name="color"
              label={gettext("Цвет записей")}
              value={@color}
              options={[
                {gettext("Статус"), "status"},
                {gettext("Услуга"), "service"},
                {gettext("Сотрудник"), "performer"},
                {gettext("Пространство"), "space"}
              ]}
            />
            <SaladUI.Button.button
              type="button"
              variant="outline"
              class="work-button work-outline journal-color-help"
              aria-label={gettext("Что означают цвета записей?")}
              aria-expanded="false"
              aria-controls="journal-color-legend"
              phx-click={Phoenix.LiveView.JS.toggle_attribute({"aria-expanded", "true", "false"})}
            >
              ?
            </SaladUI.Button.button>
            <ul
              id="journal-color-legend"
              phx-update="ignore"
              aria-live="polite"
              aria-label={gettext("Значения цветов")}
            >
            </ul>
          </form>
          <p>{gettext("Масштаб")}</p>
          <nav class="journal-preference-choices" aria-label={gettext("Масштаб расписания")}>
            <.link
              :for={minutes <- [5, 10, 15]}
              patch={journal_path(@organization.id, @branch.id, Map.put(@query, "scale", to_string(minutes)))}
              aria-current={if @scale == minutes, do: "true"}
            >
              {minutes} {gettext("мин")}
            </.link>
          </nav>
        </div>
        {render_slot(@inner_block)}
        <div
          :if={
            @view == "list" && Ritmica.Permissions.available?(@organization, :book) &&
              Ritmica.Permissions.available?(@organization, :exchange)
          }
          class="journal-preference-footer journal-preference-list"
        >
          <.link navigate={OperationsLive.path(@organization.id, :visit_exchange, @branch.id, @query)}>
            <.journal_icon name="clipboard-list" /> {gettext("Обмен с Excel")}
          </.link>
        </div>
      </div>
    </details>
    """
  end

  attr(:organization, :map, required: true)
  attr(:branches, :list, required: true)
  attr(:window_selection, :list, required: true)
  attr(:branch, :map, required: true)
  attr(:query, :map, required: true)
  attr(:feed_notice, :any, required: true)
  attr(:feed_url, :any, required: true)
  attr(:feed_active?, :boolean, required: true)

  def performer_tools(assigns) do
    ~H"""
    <div :if={@organization.role == :performer} class="journal-performer-tools">
      <nav
        :if={length(@branches) > 1}
        aria-label={gettext("Выбор филиала")}
        class="journal-preference-list"
      >
        <.link
          :for={branch <- @branches}
          data-confirm={
            if @window_selection != [] and branch.id != @branch.id,
              do: gettext("Отбросить выбранные окна и сменить филиал?")
          }
          patch={journal_path(@organization.id, branch.id, @query)}
          aria-current={if @branch.id == branch.id, do: "page"}
        >
          {branch.name}
        </.link>
      </nav>
      <RitmicaWeb.Disclosure.section
        :if={Ritmica.Permissions.available?(@organization, :calendar)}
        id="calendar-subscription"
        class="admin-detail work-card"
      >
        <:title>{gettext("Подписать календарь")}</:title>
        <div class="work-stack">
          <p class="work-hint">
            {gettext(
              "Apple Calendar и Google Calendar получают время и название услуги. Изменения появятся после следующего обновления календаря."
            )}
          </p>
          <RitmicaWeb.WorkplaceControls.toast :if={@feed_notice}>
            {@feed_notice}
          </RitmicaWeb.WorkplaceControls.toast>
          <SaladUI.Label.label :if={@feed_url} class="work-field">
            <span>{gettext("Ссылка iCalendar")}</span>
            <SaladUI.Input.input id="calendar-feed-url" type="url" readonly value={@feed_url} />
          </SaladUI.Label.label>
          <SaladUI.Button.button
            :if={@feed_url}
            variant="outline"
            type="button"
            class="work-button work-outline"
            data-copy-calendar
          >
            {gettext("Скопировать ссылку")}
          </SaladUI.Button.button>
          <SaladUI.Button.button
            :if={!@feed_url}
            variant="outline"
            type="button"
            class="work-button work-outline"
            phx-click="calendar-issue"
            phx-disable-with={gettext("Получаем…")}
            data-confirm={
              if @feed_active?,
                do: gettext("Заменить ссылку? Прежняя подписка перестанет обновляться.")
            }
          >
            {if @feed_active?, do: gettext("Заменить ссылку"), else: gettext("Получить ссылку")}
          </SaladUI.Button.button>
          <SaladUI.Button.button
            :if={@feed_active?}
            variant="outline"
            type="button"
            class="work-button work-outline"
            phx-click="calendar-revoke"
            phx-disable-with={gettext("Отзываем…")}
            data-confirm={gettext("Отозвать ссылку? Подписанный календарь перестанет получать обновления.")}
          >
            {gettext("Отозвать ссылку")}
          </SaladUI.Button.button>
        </div>
      </RitmicaWeb.Disclosure.section>
    </div>
    """
  end

  attr(:windows_mode, :boolean, required: true)
  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:query, :map, required: true)

  def more(assigns) do
    ~H"""
    <% waitlist = !@windows_mode && OperationsLive.waitlist_available?(@organization) %>
    <% window_post = OperationsLive.window_post_available?(@organization) %>
    <%= if waitlist || window_post do %>
      <SaladUI.Button.button
        id="journal-more"
        type="button"
        variant="outline"
        class="journal-control journal-icon-control"
        aria-label={gettext("Дополнительно")}
        data-tooltip={gettext("Дополнительно")}
        aria-controls="journal-more-menu"
        {%{popovertarget: "journal-more-menu"}}
      >
        <svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
          <circle :for={x <- [3, 8, 13]} cx={x} cy="8" r="1.4" />
        </svg>
      </SaladUI.Button.button>
      <SaladUI.Menu.menu
        id="journal-more-menu"
        class="journal-action-menu"
        popover="auto"
        role="group"
        aria-labelledby="journal-more"
      >
        <SaladUI.Button.button
          :if={waitlist}
          type="button"
          variant="outline"
          id="journal-waitlist"
          class="journal-action"
          aria-haspopup="dialog"
          {%{popovertarget: "journal-more-menu", popovertargetaction: "hide"}}
          phx-click={
            Phoenix.LiveView.JS.patch(
              journal_path(@organization.id, @branch.id, Map.put(@query, "waitlist", "1"))
            )
          }
        >
          <.journal_icon name="clock" /> {gettext("Лист ожидания")}
        </SaladUI.Button.button>
        <SaladUI.Button.button
          :if={window_post}
          type="button"
          variant="outline"
          id="journal-window-post"
          class="journal-action"
          aria-haspopup="dialog"
          {%{popovertarget: "journal-more-menu", popovertargetaction: "hide"}}
          phx-click={
            Phoenix.LiveView.JS.patch(
              journal_path(@organization.id, @branch.id, Map.put(@query, "window_post", "1"))
            )
          }
        >
          <.journal_icon name="image" /> {gettext("Создать картинку свободных окон")}
        </SaladUI.Button.button>
      </SaladUI.Menu.menu>
    <% end %>
    """
  end
end
