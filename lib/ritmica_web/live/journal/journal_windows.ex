defmodule RitmicaWeb.JournalWindows do
  @moduledoc "Фильтры и действия для окон, доступность исполнителя и сводка смен."
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.JournalComponents
  import RitmicaWeb.JournalPaths, only: [journal_path: 3]
  alias RitmicaWeb.OperationsNavigation

  attr(:windows_mode, :boolean, required: true)
  attr(:own_availability, :boolean, required: true)
  attr(:window_services, :list, required: true)
  attr(:window_service_ids, :list, required: true)
  attr(:window_forms, :list, required: true)
  attr(:params, :map, required: true)

  def filters(assigns) do
    ~H"""
    <div :if={@windows_mode || (@own_availability && @window_services != [])} class="journal-window-filters">
      <% label =
        case @window_service_ids do
          [] -> if @own_availability, do: gettext("Свободное время"), else: gettext("Все услуги")
          [id] -> Enum.find_value(@window_services, gettext("Услуга"), fn s -> if s.id == id, do: s.name end)
          ids -> gettext("Услуги (%{count})", count: length(ids))
        end %>
      <SaladUI.Button.button
        type="button"
        variant="outline"
        class="journal-control journal-service-trigger"
        aria-label={label}
        aria-controls="window-service-filter"
        {%{popovertarget: "window-service-filter"}}
      >
        <span class="journal-service-name">{label}</span> <.journal_icon name="chevron-down" />
      </SaladUI.Button.button>
      <.filter_menu
        id="window-service-filter"
        field="window_service"
        all={if @own_availability, do: gettext("Без выбора услуги"), else: gettext("Все услуги")}
        selected={@window_service_ids}
        items={@window_services}
      />
      <form :if={@window_forms != []} phx-change="window-filter">
        <RitmicaWeb.FilterBar.select
          id="window-form-filter"
          name="window_form"
          label={gettext("Как видит клиент")}
          options={[{gettext("В кабинете"), ""} | @window_forms]}
          value={@params["window_form"]}
        />
      </form>
    </div>
    """
  end

  attr(:window_selecting, :boolean, required: true)
  attr(:window_selection, :list, required: true)
  attr(:branch, :map, required: true)
  attr(:active_performers, :list, required: true)
  attr(:day, Date, required: true)
  attr(:selected_staff, :list, required: true)
  attr(:performers, :list, required: true)

  def selection(assigns) do
    ~H"""
    <SaladUI.Card.card
      :if={@window_selecting}
      class="window-selection"
      role="region"
      aria-label={gettext("Добавить несколько окон")}
    >
      <div class="window-selection-heading">
        <strong>{gettext("Добавить несколько окон")}</strong>
        <SaladUI.Button.button
          type="button"
          variant="outline"
          class="ritmica-dialog-close"
          aria-label={gettext("Отменить выбор")}
          data-confirm={if @window_selection != [], do: gettext("Отбросить выбранные окна?")}
          phx-click="window-select"
        >
          <span class="work-sr-only">{gettext("Отменить выбор")}</span>
        </SaladUI.Button.button>
      </div>
      <p>{gettext("Выберите интервалы в расписании. Повторное нажатие снимет выбор.")}</p>
      <strong aria-live="polite">{@branch.name} · {gettext("Выбрано")} {length(@window_selection)}</strong>
      <RitmicaWeb.Disclosure.section :if={@active_performers != []} id="window-manual-entry">
        <:title>{gettext("Выбрать интервал по времени")}</:title>
        <% {opens, closes} = Ritmica.Organizations.LocationDetails.default_window(@branch, @day) %>
        <form id="window-manual-form" phx-submit="window-add-selection" class="work-stack">
          <RitmicaWeb.AdminFields.field
            type="select"
            id="window-selection-person"
            name="person"
            label={gettext("Сотрудник")}
            options={for p <- @active_performers, do: {p.name, p.id}}
            value={List.first(@selected_staff) || hd(@active_performers).id}
          />
          <RitmicaWeb.AdminFields.field type="date" name="date" value={@day} label={gettext("Дата")} required />
          <RitmicaWeb.AdminFields.field type="time" name="start" value={opens} label={gettext("Начало")} required />
          <RitmicaWeb.AdminFields.field type="time" name="end" value={closes} label={gettext("Конец")} required />
          <RitmicaWeb.WorkplaceControls.button variant="outline">
            {gettext("Добавить или снять интервал")}
          </RitmicaWeb.WorkplaceControls.button>
        </form>
      </RitmicaWeb.Disclosure.section>
      <div class="window-chips">
        <RitmicaWeb.WorkplaceControls.button
          :for={{item, index} <- Enum.with_index(@window_selection)}
          variant="outline"
          phx-click="window-drop"
          aria-label={gettext("Снять выбор, %{time}", time: window_selection_label(item))}
          phx-value-index={index}
        >
          {window_selection_label(item)} · {Enum.find_value(@performers, fn p -> p.id == item.person && p.name end)}
          <span aria-hidden="true">×</span>
        </RitmicaWeb.WorkplaceControls.button>
      </div>
      <RitmicaWeb.WorkplaceControls.button
        disabled={@window_selection == []}
        variant="primary"
        id="window-batch-trigger"
        phx-click="window-batch"
      >
        {gettext("Добавить")} ({length(@window_selection)})
      </RitmicaWeb.WorkplaceControls.button>
    </SaladUI.Card.card>
    """
  end

  attr(:windows_mode, :boolean, required: true)
  attr(:params, :map, required: true)
  attr(:manual_windows, :list, required: true)
  attr(:pro_schedule, :boolean, required: true)
  attr(:window_service_ids, :list, required: true)
  attr(:window_slots, :list, required: true)
  attr(:branch, :map, required: true)
  attr(:active_performers, :list, required: true)
  attr(:services, :list, required: true)
  attr(:selected_staff, :list, required: true)
  attr(:day, Date, required: true)
  attr(:window_reason, :any, required: true)
  attr(:window_selecting, :boolean, required: true)
  attr(:organization, :map, required: true)

  def intervals(assigns) do
    ~H"""
    <details
      :if={
        (@windows_mode && (@params["window_service"] not in [nil, ""] || @manual_windows != [])) ||
          (@pro_schedule && @manual_windows != [])
      }
      id="journal-schedule-intervals"
      class="journal-pop schedule-intervals"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
    >
      <summary class="journal-control">
        {if @pro_schedule, do: gettext("Технические закрытия"), else: gettext("Интервалы")}
      </summary>
      <div class="journal-pop-panel">
        <div :if={@windows_mode && @window_service_ids != []} class="window-starts" aria-live="polite">
          <strong>{gettext("Доступное начало")}</strong>
          <span :if={@window_slots == []} class="ritmica-empty-inline">{gettext("Нет доступного времени")}</span>
          <span :for={slot <- @window_slots}>
            <span :if={length(@window_service_ids) > 1}>{slot.service_name} · </span>{slot.performer_name} · {local(
              slot.starts_at,
              @branch.time_zone,
              "%d.%m %H:%M"
            )}
          </span>
        </div>
        <details
          :if={@windows_mode && @window_service_ids != [] && @active_performers != []}
          phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
        >
          <summary>{gettext("Проверить конкретное время")}</summary>
          <form phx-submit="window-explain" phx-change="window-check-change">
            <RitmicaWeb.AdminFields.field
              :if={length(@window_service_ids) > 1}
              type="select"
              id="window-check-service"
              name="service"
              label={gettext("Услуга")}
              options={for s <- @services, s.id in @window_service_ids, do: {s.name, s.id}}
              value={hd(@window_service_ids)}
            />
            <RitmicaWeb.AdminFields.field
              type="select"
              id="window-check-person"
              name="person"
              label={gettext("Сотрудник")}
              options={for p <- @active_performers, do: {p.name, p.id}}
              value={List.first(@selected_staff) || hd(@active_performers).id}
            />
            <RitmicaWeb.AdminFields.field
              type="datetime-local"
              name="start"
              label={gettext("Начало")}
              value={"#{@day}T10:00"}
              required
            />
            <RitmicaWeb.WorkplaceControls.button variant="outline">
              {gettext("Проверить время")}
            </RitmicaWeb.WorkplaceControls.button>
            <p :if={@window_reason} role="status">{@window_reason}</p>
          </form>
        </details>
        <ul :if={@manual_windows != []} class="window-rules">
          <li :for={w <- @manual_windows}>
            {local(w.starts_at, @branch.time_zone, "%d.%m %H:%M")} – {local(w.ends_at, @branch.time_zone, "%H:%M")} · {cond do
              w.kind == :closed ->
                gettext("Закрыто")

              w.kind == :exact ->
                gettext("Точный старт") <> " " <> local(w.session_start, @branch.time_zone, "%H:%M")

              true ->
                gettext("Открыто")
            end}
            {if w.service_ids,
              do:
                Enum.map_join(w.service_ids, ", ", fn id ->
                  case Enum.find(@services, &(&1.id == id)) do
                    nil -> gettext("Недоступная услуга")
                    s -> s.name
                  end
                end),
              else: gettext("Все услуги")}
            <RitmicaWeb.WorkplaceControls.button
              :for={
                {scope, label} <- [
                  {"one", if(@window_selecting, do: gettext("Выбрать"), else: gettext("Это окно"))},
                  {"following", gettext("Это и следующие")}
                ]
              }
              :if={Ritmica.WindowAccess.can_edit?(@organization)}
              variant="outline"
              phx-click="window-existing"
              phx-value-id={w.id}
              phx-value-scope={scope}
            >
              {label}
            </RitmicaWeb.WorkplaceControls.button>
            <RitmicaWeb.WorkplaceControls.button
              :if={Ritmica.WindowAccess.can_edit?(@organization)}
              variant="outline"
              phx-click="window-remove"
              phx-value-id={w.id}
              data-confirm={gettext("Снять это правило?")}
            >
              {gettext("Снять правило")}
            </RitmicaWeb.WorkplaceControls.button>
          </li>
        </ul>
      </div>
    </details>
    """
  end

  attr(:windows_mode, :boolean, required: true)
  attr(:window_selecting, :boolean, required: true)
  attr(:active_performers, :list, required: true)
  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:day, Date, required: true)
  attr(:query, :map, required: true)

  def create_menu(assigns) do
    ~H"""
    <div
      :if={
        @windows_mode && !@window_selecting && @active_performers != [] &&
          (Ritmica.WindowAccess.can_edit?(@organization) ||
             (RitmicaWeb.GroupNavigation.enabled?(@organization) &&
                Ritmica.WindowAccess.can_place_groups?(@organization)))
      }
      class="window-create"
    >
      <RitmicaWeb.WorkplaceControls.button
        id="window-open"
        type="button"
        variant="primary"
        aria-controls="window-create-menu"
        {%{popovertarget: "window-create-menu"}}
      >
        {if Ritmica.WindowAccess.calculated?(@organization),
          do: gettext("Действия с планом"),
          else: gettext("Добавить окно")} <.journal_icon name="chevron-down" />
      </RitmicaWeb.WorkplaceControls.button>
      <SaladUI.Menu.menu
        id="window-create-menu"
        class="journal-action-menu"
        popover="auto"
        role="group"
        aria-label={gettext("Добавить окно")}
      >
        <.link
          :if={
            Ritmica.WindowAccess.calculated?(@organization) &&
              Ritmica.Permissions.available?(@organization, :edit_schedule)
          }
          class="journal-action"
          navigate={"/panel/companies/#{@organization.id}/locations/#{@branch.id}/work-schedule?#{URI.encode_query(%{"date" => @day, "journal" => URI.encode_query(Map.take(@query, RitmicaWeb.JournalPaths.filter_keys()))})}"}
        >
          {gettext("Редактировать смену")}
        </.link>
        <.link
          :if={Ritmica.WindowAccess.can_edit?(@organization)}
          class="journal-action"
          patch={
            journal_path(@organization.id, @branch.id, Map.merge(@query, %{"window" => "1", "kind" => "closed"}))
          }
        >
          {gettext("Техническое закрытие")}
        </.link>
        <.link
          :if={
            Ritmica.WindowAccess.calculated?(@organization) && RitmicaWeb.GroupNavigation.enabled?(@organization) &&
              Ritmica.WindowAccess.can_place_groups?(@organization)
          }
          class="journal-action"
          patch={
            journal_path(@organization.id, @branch.id, Map.merge(@query, %{"window" => "1", "kind" => "group"}))
          }
        >
          {gettext("Групповое занятие")}
        </.link>
        <SaladUI.Button.button
          :if={!Ritmica.WindowAccess.calculated?(@organization)}
          variant="outline"
          type="button"
          class="journal-action"
          phx-click="window-new"
          {%{popovertarget: "window-create-menu", popovertargetaction: "hide"}}
        >
          {gettext("Одно окно")}
        </SaladUI.Button.button>
        <SaladUI.Button.button
          :if={Ritmica.WindowAccess.can_open?(@organization)}
          variant="outline"
          type="button"
          class="journal-action"
          phx-click="window-select"
          {%{popovertarget: "window-create-menu", popovertargetaction: "hide"}}
        >
          {gettext("Несколько окон")}
        </SaladUI.Button.button>
      </SaladUI.Menu.menu>
    </div>
    """
  end

  attr(:own_availability, :boolean, required: true)
  attr(:window_service_ids, :list, required: true)
  attr(:window_slots, :list, required: true)
  attr(:branch, :map, required: true)

  def availability(assigns) do
    ~H"""
    <section
      :if={@own_availability && @window_service_ids != []}
      id="journal-own-availability"
      class="journal-own-availability"
      aria-labelledby="journal-own-availability-title"
      aria-live="polite"
    >
      <strong id="journal-own-availability-title">{gettext("Свободное время")}</strong>
      <p :if={@window_slots == []} class="ritmica-empty-inline">{gettext("Нет доступного времени")}</p>
      <ul :if={@window_slots != []}>
        <li :for={slot <- @window_slots}>
          <span :if={length(@window_service_ids) > 1}>{slot.service_name}  · </span>
          <time datetime={DateTime.to_iso8601(slot.starts_at)}>
            {local(slot.starts_at, @branch.time_zone, "%H:%M")}
          </time>
        </li>
      </ul>
    </section>
    """
  end

  attr(:windows_mode, :boolean, required: true)
  attr(:organization, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:query, :map, required: true)
  attr(:calendar_data, :map, required: true)
  attr(:view, :string, required: true)
  attr(:performers, :list, required: true)

  def summary(assigns) do
    ~H"""
    <.link
      :if={@windows_mode && OperationsNavigation.window_post_available?(@organization)}
      navigate={
        OperationsNavigation.path(@organization.id, :waitlist, @branch.id, %{"journal" => URI.encode_query(@query)})
      }
      class="work-inline-link"
    >
      {gettext("Лист ожидания")}
    </.link>
    <RitmicaWeb.Disclosure.section
      :if={
        @windows_mode && Ritmica.WindowAccess.calculated?(@organization) && @calendar_data &&
          @view != "list"
      }
      id="schedule-summary"
      class="work-card admin-card"
    >
      <:title>{gettext("Смены и исключения")}</:title>
      <% summary = @calendar_data.scheduleSummary %>
      <p>
        {gettext("По плану %{plan} мин · Занято %{busy} мин · Свободно %{free} мин",
          plan: summary.planned,
          busy: summary.planned - summary.free,
          free: summary.free
        )}
      </p>
      <ul>
        <li :for={w <- @calendar_data.workingWindows}>
          {Enum.find_value(@performers, "", &(to_string(&1.id) == w.resourceId && &1.name))} · {String.slice(
            w.start,
            0,
            10
          )} · {String.slice(w.start, 11, 5)}–{String.slice(w.end, 11, 5)}
        </li>
      </ul>
    </RitmicaWeb.Disclosure.section>
    """
  end
end
