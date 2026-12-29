defmodule RitmicaWeb.StaffScheduleDialog do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  def title(:edit), do: gettext("Изменить рабочее время")
  def title(:cancel), do: gettext("Отмена рабочего дня")
  def title(:add_day), do: gettext("Добавить рабочий день")
  def title(:add), do: gettext("Добавить рабочие дни")
  def title(:remove), do: gettext("Убрать рабочие дни")
  def title(:online), do: gettext("Время для онлайн-записи")

  def dialog(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog open id="staff-schedule-dialog" phx-hook="GroupSheet"
      class={["work-card journal-sale-dialog staff-schedule-dialog", @plan && "staff-plan-dialog"]}
      aria-labelledby="staff-schedule-title" data-return-focus={@trigger}>
      <header class="staff-dialog-heading">
        <div>
          <h2 id="staff-schedule-title">
            {cond do
              @confirming_shift_delete -> gettext("Удалить смену?")
              @plan -> gettext("Настройка графика")
              true -> title(@mode)
            end}
          </h2>
          <time :if={!@plan && @mode in [:edit, :add_day, :cancel, :online]} datetime={Date.to_iso8601(@day)}>{Calendar.strftime(@day, "%d.%m.%Y")}</time>
        </div>
        <div class="staff-dialog-actions">
          <SaladUI.Button.button :if={@can_delete_shift && !@confirming_shift_delete} id="staff-plan-delete-shift" type="button" variant="outline"
            class="work-button work-outline staff-plan-delete-shift" aria-label={gettext("Удалить смену")}
            data-tooltip={gettext("Удалить смену")}
            phx-mounted={if @restore_delete_focus, do: Phoenix.LiveView.JS.focus()}
            phx-click="delete_shift_prompt" phx-target={@target}>
            <RitmicaWeb.JournalComponents.journal_icon name="trash-2" />
          </SaladUI.Button.button>
          <SaladUI.Button.button type="button" aria-label={gettext("Закрыть")} data-group-close class="ritmica-dialog-close"
            phx-click="close" phx-target={@target}></SaladUI.Button.button>
        </div>
      </header>

      <div :if={!@plan} class="staff-dialog-person">
        <RitmicaWeb.StaffAvatar.avatar name={@person.name} photo={Map.get(@person, :thumbnail_data)} size={:medium} />
        <div><strong>{@person.name}</strong><small>{RitmicaWeb.Values.staff_position(@person) || gettext("Без должности")}</small></div>
      </div>
      <.schedule_impact :if={!@plan} occupied={@occupied} windows={@windows}
        access={@access} branch={@branch} day={@day} person={@person} />
      <form :if={@confirming_shift_delete} id="staff-plan-delete-confirm" phx-submit="delete_shift" phx-target={@target} class="staff-dialog-form">
        <p>{gettext("%{person} · %{date}", person: @person.name, date: plan_date_label(@day))}</p>
        <p class="work-hint">{gettext("Этот день станет выходным.")}</p>
        <p :if={is_binary(@error)} role="alert" class="work-alert work-alert-error">{@error}</p>
        <footer class="staff-dialog-footer">
          <SaladUI.Button.button id="staff-plan-delete-back" type="button" variant="outline" class="work-button work-outline"
            phx-mounted={Phoenix.LiveView.JS.focus()}
            phx-click="delete_shift_back" phx-target={@target}>{gettext("Отмена")}</SaladUI.Button.button>
          <SaladUI.Button.button type="submit" class="work-button work-danger" phx-disable-with={gettext("Удаляем…")}>{gettext("Удалить")}</SaladUI.Button.button>
        </footer>
      </form>

      <form :if={!@confirming_shift_delete} id="staff-schedule-form" data-admin-editor data-editor-key={@trigger}
        data-editor-selection={Jason.encode!([Enum.sort(@days), Enum.map(@plan_people, & &1.id), @plan && Enum.sort(@preview.selected)])} phx-submit="save" phx-change="change" phx-target={@target} class="staff-dialog-form">
        <p :if={@mode in [:cancel, :remove]} class="work-hint">
          {if @mode == :cancel, do: gettext("Рабочий день сотрудника будет отменён."), else: gettext("Выберите рабочие дни, которые хотите убрать.")}
          {gettext("Записи за это время сначала нужно перенести на другое время или к другому сотруднику.")}
        </p>

        <.plan_people :if={@plan} people={@plan_people} available={@plan_available_people} target={@target} />
        <.plan_fields :if={@plan} plan={@plan} preview={@preview} month={@month} mode={@mode} min_date={@min_date}
          days={@days} working={@working} target={@target} day={@day} shifts={@shifts} breaks={@breaks} error={@error} />

        <% impact_count = length(@occupied) + length(@windows) %>
        <RitmicaWeb.Disclosure.section :if={@plan && impact_count > 0} id="staff-plan-impact" class="staff-plan-impact">
          <:title>{gettext("Занятые интервалы и исключения (%{count})", count: impact_count)}</:title>
          <.schedule_impact occupied={@occupied} windows={@windows} access={@access} branch={@branch} day={@day}
            person={if length(@plan_people) == 1, do: hd(@plan_people)} />
        </RitmicaWeb.Disclosure.section>

        <RitmicaWeb.MonthCalendar.calendar :if={!@plan && @mode in [:add, :remove]} month={@month} target={@target} days={@days} working={@working} mode={@mode} />

        <div :if={!@plan && @mode in [:edit, :add, :add_day]} class="staff-dialog-fields">
          <.intervals title={gettext("Рабочее время")} field="shifts" rows={@shifts} target={@target} conflict={shift_conflict(@error)} />
          <.intervals title={gettext("Перерывы")} field="breaks" rows={@breaks} target={@target} conflict={nil} />
        </div>

        <div :if={@mode == :online} class="staff-dialog-fields">
          <div role="group" aria-label={gettext("Время для записи онлайн")}>
            <p>{gettext("Время для записи онлайн")}</p>
            <div class="workdays-hours">
              <SaladUI.Label.label class="work-field"><span>{gettext("С")}</span><RitmicaWeb.WorkplaceControls.input type="time" name="range[from]" value={@range["from"]} /></SaladUI.Label.label>
              <SaladUI.Label.label class="work-field"><span>{gettext("До")}</span><RitmicaWeb.WorkplaceControls.input type="time" name="range[to]" value={@range["to"]} /></SaladUI.Label.label>
            </div>
          </div>
          <p :if={@slots == []} class="work-hint">{gettext("В этот день у сотрудника нет рабочих часов.")}</p>
          <fieldset :for={{key, label, minutes} <- slot_groups(@slots, @range)} class="staff-slot-group">
            <legend>{label} ({Enum.count(minutes, &MapSet.member?(@online, &1))} {gettext("из")} {length(minutes)})</legend>
            <SaladUI.Button.button type="button" class="work-button work-outline" phx-click="slot_group" phx-value-key={key} phx-target={@target}>
              {if Enum.all?(minutes, &MapSet.member?(@online, &1)), do: gettext("Снять выбор"), else: gettext("Выбрать все")}
            </SaladUI.Button.button>
            <div class="staff-slot-grid">
              <SaladUI.Button.button :for={minute <- minutes} type="button" aria-pressed={to_string(MapSet.member?(@online, minute))}
                phx-click="slot" phx-value-minute={minute} phx-target={@target}>{minute_label(minute)}</SaladUI.Button.button>
            </div>
          </fieldset>
        </div>

        <p :if={is_binary(@error)} role="alert" class="work-alert work-alert-error">{@error}</p>
        <footer class="staff-dialog-footer">
          <SaladUI.Button.button :if={@mode == :online} type="button" class="work-button work-outline" phx-click="reset" phx-target={@target}>{gettext("Сбросить изменения")}</SaladUI.Button.button>
          <SaladUI.Button.button type="button" class="work-button work-outline" phx-click="close" phx-target={@target}>{gettext("Отмена")}</SaladUI.Button.button>
          <SaladUI.Button.button type="submit" class={["work-button", if(@mode == :cancel, do: "work-danger", else: "work-primary")]}
            disabled={if @plan, do: @plan_people == [] or plan_save_disabled?(@plan, @preview), else: (@mode in [:add, :remove] && MapSet.size(@days) == 0) || (@mode == :online && @slots == [])}
            phx-disable-with={gettext("Сохраняем…")}>
            {case {@plan, @mode} do
              {plan, _} when is_map(plan) -> gettext("Сохранить")
              {_, :cancel} -> gettext("Подтвердить отмену")
              {_, :edit} -> gettext("Изменить")
              _ -> gettext("Сохранить")
            end}
          </SaladUI.Button.button>
        </footer>
      </form>
    </RitmicaWeb.WorkplaceControls.dialog>
    """
  end

  defp plan_people(assigns) do
    assigns = assign(assigns, :selected, MapSet.new(assigns.people, & &1.id))

    ~H"""
    <div class="staff-plan-group" role="group" aria-labelledby="staff-plan-people-label">
      <h3 id="staff-plan-people-label">{gettext("Сотрудники")}</h3>
      <div class="staff-plan-chips">
        <div id="staff-plan-person-chips" class="staff-plan-chip-list">
          <SaladUI.Button.button :for={person <- @people} id={"staff-plan-person-#{person.id}"} type="button" variant="outline"
            class="work-button work-outline staff-plan-chip" phx-click="plan_person" phx-target={@target}
            phx-value-id={person.id} aria-label={gettext("Убрать сотрудника %{name}", name: person.name)}>
            <RitmicaWeb.StaffAvatar.avatar name={person.name} photo={Map.get(person, :thumbnail_data)} />
            <span>{person.name}</span><span aria-hidden="true">×</span>
          </SaladUI.Button.button>
        </div>
        <SaladUI.Button.button id="staff-plan-add-person" type="button" variant="outline" class="work-button work-outline staff-plan-add"
          aria-label={gettext("Добавить сотрудников")} aria-controls="staff-plan-available"
          {%{popovertarget: "staff-plan-available"}}>{gettext("+ Добавить")}</SaladUI.Button.button>
        <div id="staff-plan-available" popover="auto" class="staff-plan-people-list" role="group" aria-label={gettext("Сотрудники локации")}>
          <SaladUI.Button.button :for={person <- @available} id={"staff-plan-pick-#{person.id}"} type="button" variant="outline" class="work-button work-outline"
            phx-click="plan_person" phx-target={@target} phx-value-id={person.id} aria-pressed={to_string(MapSet.member?(@selected, person.id))}>
            <RitmicaWeb.StaffAvatar.avatar name={person.name} photo={Map.get(person, :thumbnail_data)} />
            <span>{person.name}</span><span :if={MapSet.member?(@selected, person.id)} class="staff-plan-picked" aria-hidden="true">✓</span>
          </SaladUI.Button.button>
        </div>
      </div>
    </div>
    """
  end

  defp schedule_impact(assigns) do
    ~H"""
    <section :if={@occupied != []}><strong>{gettext("Занятые интервалы")}</strong>
      <ul><li :for={o <- @occupied}>{Calendar.strftime(DateTime.shift_zone!(o.starts_at,@branch.time_zone),"%d.%m %H:%M")} – {Calendar.strftime(DateTime.shift_zone!(o.ends_at,@branch.time_zone),"%d.%m %H:%M")}<span :if={Map.get(o, :person_name)}> · {o.person_name}</span></li></ul>
    </section>
    <section :if={@windows != []}>
      <strong>{gettext("Ручные окна на выбранные даты")}</strong>
      <ul><li :for={w <- @windows}>{Calendar.strftime(DateTime.shift_zone!(w.starts_at,@branch.time_zone),"%d.%m %H:%M")} – {Calendar.strftime(DateTime.shift_zone!(w.ends_at,@branch.time_zone),"%H:%M")} · {if w.kind == :closed, do: gettext("Закрыто"), else: gettext("Открыто")}<span :if={Map.get(w, :person_name)}> · {w.person_name}</span></li></ul>
      <% pro_schedule = Ritmica.WindowAccess.calculated?(@access) %>
      <.link :if={@person && (pro_schedule || RitmicaWeb.JournalPaths.windows_enabled?())}
        navigate={RitmicaWeb.JournalPaths.schedule_exceptions(@access, @branch.id, @day, @person.id)}
        class="work-button work-outline">
        {if pro_schedule, do: gettext("Перейти в расписание"), else: gettext("Перейти в окна")}
      </.link>
    </section>
    """
  end

  defp plan_fields(assigns) do
    pattern = assigns.plan["pattern"]

    weeks_error = if pattern != "manual", do: plan_count_error(assigns.plan["weeks"], 8)

    working_days_error =
      if pattern == "cycle", do: plan_count_error(assigns.plan["working_days"], 56)

    days_off_error = if pattern == "cycle", do: plan_count_error(assigns.plan["days_off"], 56)

    assigns =
      assign(assigns,
        weeks_error: weeks_error,
        working_days_error: working_days_error,
        days_off_error: days_off_error,
        template_error?:
          !assigns.preview.valid? && is_nil(weeks_error || working_days_error || days_off_error)
      )

    ~H"""
    <div class="staff-plan-fields">
      <div class="staff-plan-group" role="group" aria-labelledby="staff-plan-dates-label">
        <h3 id="staff-plan-dates-label">{if @plan["pattern"] == "manual", do: gettext("Даты"), else: gettext("Начало шаблона")}</h3>
        <div :if={@plan["pattern"] == "manual"} class="staff-plan-chips">
          <div id="staff-plan-date-chips" class="staff-plan-chip-list">
            <SaladUI.Button.button :for={date <- Enum.sort(@days, Date)} id={"staff-plan-date-#{date}"} type="button" variant="outline" class="work-button work-outline staff-plan-chip"
              phx-click="plan_day" phx-target={@target} phx-value-date={date}
              data-date={Date.to_iso8601(date)}
              aria-label={gettext("Убрать дату %{date}", date: plan_date_label(date))}>
              <time datetime={Date.to_iso8601(date)}>{plan_date_label(date)}</time><span aria-hidden="true">×</span>
            </SaladUI.Button.button>
          </div>
          <SaladUI.Button.button id="staff-plan-add-dates" type="button" variant="outline" class="work-button work-outline staff-plan-add"
            aria-controls="staff-plan-calendar" {%{popovertarget: "staff-plan-calendar"}}>{gettext("+ Добавить даты")}</SaladUI.Button.button>
          <div id="staff-plan-calendar" popover="auto" class="staff-plan-calendar" role="group" aria-label={gettext("Выберите даты")}>
            <div id="staff-plan-calendar-picker" phx-hook="PlanCalendar" phx-target={@target} phx-update="ignore"
              data-dates={calendar_dates(@days)} data-working={calendar_dates(@working)} data-working-only={to_string(@mode == :remove)}>
              <calendar-multi locale={Ritmica.Gettext.locale()} first-day-of-week="1"
                format-weekday="short" focused-date={calendar_focus(@month, @day, @min_date)} min={@min_date} today={@min_date} max="9998-12-31">
                <span slot="previous" role="img" aria-label={gettext("Предыдущий месяц")}>‹</span>
                <calendar-heading slot="heading" month="long" year="numeric" aria-hidden="true"></calendar-heading>
                <span slot="next" role="img" aria-label={gettext("Следующий месяц")}>›</span>
                <calendar-month></calendar-month>
              </calendar-multi>
            </div>
            <p class="staff-working-legend work-hint">{gettext("Есть смена")}</p>
          </div>
        </div>
        <time :if={@plan["pattern"] != "manual"} class="staff-plan-chip" datetime={Date.to_iso8601(@day)}>{plan_date_label(@day)}</time>
      </div>

      <div :if={@mode not in [:remove, :cancel]} class="staff-plan-template">
        <RitmicaWeb.SelectField.select id="staff-plan-pattern" name="plan[pattern]" label={gettext("Выбор шаблона")}
          value={@plan["pattern"]} options={[{gettext("Без шаблона"), "manual"}, {gettext("По дням недели"), "weekly"}, {gettext("По сменам"), "cycle"}]} />

        <fieldset :if={@plan["pattern"] == "weekly"} class="staff-plan-weekdays">
          <legend>{gettext("Рабочие дни")}</legend>
          <input type="hidden" name="plan[weekdays][]" value="" />
          <SaladUI.Label.label :for={{label, value} <- weekdays()}>
            <RitmicaWeb.WorkplaceControls.checkbox name="plan[weekdays][]" value={value}
              checked={value in List.wrap(@plan["weekdays"])} /> {label}
          </SaladUI.Label.label>
        </fieldset>

        <div :if={@plan["pattern"] == "cycle"} class="staff-plan-cycle">
          <RitmicaWeb.AdminFields.field type="number" name="plan[working_days]" unit={gettext("дн.")} label={gettext("Рабочих дней подряд")}
            value={@plan["working_days"]} error={@working_days_error} min="1" max="56" required />
          <RitmicaWeb.AdminFields.field type="number" name="plan[days_off]" unit={gettext("дн.")} label={gettext("Выходных подряд")}
            value={@plan["days_off"]} error={@days_off_error} min="1" max="56" required />
        </div>

        <RitmicaWeb.AdminFields.field :if={@plan["pattern"] != "manual"}
          type="number" name="plan[weeks]" label={gettext("Срок действия")} unit={gettext("нед.")} value={@plan["weeks"]}
          error={@weeks_error} min="1" max="8" required />
      </div>

      <fieldset :if={@mode not in [:remove, :cancel] && (@plan["pattern"] == "manual" || @preview.working?)} class="staff-plan-day-kind">
        <legend class="work-sr-only">{gettext("Тип дня")}</legend>
        <SaladUI.Card.card class={plan_card_class(@plan["pattern"] != "manual" || @plan["status"] == "working")}>
          <SaladUI.Label.label :if={@plan["pattern"] == "manual"} class="staff-plan-day-label">
            <RitmicaWeb.WorkplaceControls.input type="radio" name="plan[status]" value="working" checked={@plan["status"] == "working"} />
            {gettext("Рабочий день")}
          </SaladUI.Label.label>
          <div :if={if @plan["pattern"] == "manual", do: @plan["status"] == "working", else: @preview.working?} class="staff-dialog-fields">
            <.intervals title={gettext("Рабочее время")} field="shifts" rows={@shifts} target={@target} conflict={shift_conflict(@error)} />
            <.intervals title={gettext("Перерывы")} field="breaks" rows={@breaks} target={@target} conflict={nil} />
          </div>
        </SaladUI.Card.card>

        <SaladUI.Card.card :if={@plan["pattern"] == "manual"} class={plan_card_class(@plan["status"] == "closed")}>
          <SaladUI.Label.label class="staff-plan-day-label">
            <RitmicaWeb.WorkplaceControls.input type="radio" name="plan[status]" value="closed" checked={@plan["status"] == "closed"} />
            {gettext("Выходной")}
          </SaladUI.Label.label>
        </SaladUI.Card.card>
      </fieldset>

      <SaladUI.Card.card :if={@mode in [:remove, :cancel]} class="staff-plan-section is-selected">
        <p class="staff-plan-day-label">{gettext("Выходной")}</p>
      </SaladUI.Card.card>

      <div :if={@template_error? || @preview.past? || @preview.valid? && (@preview.dates == [] || @plan["pattern"] != "manual")}>
        <p :if={@preview.past?} class="work-hint">{gettext("Исключите прошедшие даты или откройте шаблон от новой даты.")}</p>
        <p :if={@template_error?} class="work-hint">{gettext("Укажите рабочие дни и проверьте параметры шаблона.")}</p>
        <p :if={@preview.valid? && @preview.dates == []} class="work-hint">{gettext("Отметьте дни в календаре.")}</p>
        <RitmicaWeb.Disclosure.section :if={@plan["pattern"] != "manual" && @preview.dates != []} id="staff-plan-preview">
          <:title>{gettext("Даты по шаблону (%{count})", count: MapSet.size(@preview.selected))}</:title>
          <ul class="staff-plan-chips staff-plan-template-dates">
            <li :for={{date, kind} <- @preview.dates} data-date={Date.to_iso8601(date)}
              data-selected={to_string(MapSet.member?(@preview.selected, date))}>
              <SaladUI.Button.button type="button" class="work-button work-outline staff-plan-chip" variant="outline"
                aria-pressed={to_string(MapSet.member?(@preview.selected, date))}
                phx-click="plan_day" phx-target={@target} phx-value-date={date}
                aria-label={gettext("%{action} %{date}", date: RitmicaWeb.Values.date_label(date), action: plan_date_action(@preview.selected, date))}>
                <time datetime={Date.to_iso8601(date)}>{plan_date_label(date)}</time>
                <small :if={kind == :closed}>{gettext("Выходной")}</small>
                <span aria-hidden="true">{if MapSet.member?(@preview.selected, date), do: "×", else: "+"}</span>
              </SaladUI.Button.button>
            </li>
          </ul>
        </RitmicaWeb.Disclosure.section>
      </div>

      <SaladUI.Label.label :if={@preview.replace?} class="staff-plan-replace">
        <RitmicaWeb.WorkplaceControls.checkbox name="plan[replace]" value="true" checked={@plan["replace"] == "true"} />
        {gettext("Заменить график на выбранных датах")}
      </SaladUI.Label.label>
    </div>
    """
  end

  defp plan_count_error(raw, limit) do
    unless RitmicaWeb.WorkdayTemplate.valid_count?(raw, limit),
      do: gettext("Укажите число от 1 до %{limit}.", limit: limit)
  end

  defp plan_card_class(true), do: "staff-plan-section is-selected"
  defp plan_card_class(false), do: "staff-plan-section"

  defp calendar_dates(dates), do: dates |> Enum.sort(Date) |> Enum.join(" ")

  defp calendar_focus(month, day, min_date) do
    date = if Date.beginning_of_month(day) == month, do: day, else: month
    if Date.before?(date, min_date), do: min_date, else: date
  end

  defp weekdays do
    [
      {gettext("Пн"), "1"},
      {gettext("Вт"), "2"},
      {gettext("Ср"), "3"},
      {gettext("Чт"), "4"},
      {gettext("Пт"), "5"},
      {gettext("Сб"), "6"},
      {gettext("Вс"), "7"}
    ]
  end

  defp plan_date_label(date) do
    months = [
      gettext("янв."),
      gettext("февр."),
      gettext("мар."),
      gettext("апр."),
      gettext("мая"),
      gettext("июня"),
      gettext("июля"),
      gettext("авг."),
      gettext("сент."),
      gettext("окт."),
      gettext("нояб."),
      gettext("дек.")
    ]

    {weekday, _} = Enum.at(weekdays(), Date.day_of_week(date) - 1)
    "#{date.day} #{Enum.at(months, date.month - 1)}, #{String.downcase(weekday)}"
  end

  defp plan_date_action(selected, date) do
    if MapSet.member?(selected, date), do: gettext("Исключить"), else: gettext("Вернуть")
  end

  defp plan_save_disabled?(plan, preview) do
    preview.past? or MapSet.size(preview.selected) == 0 or
      (preview.replace? and plan["replace"] != "true")
  end

  defp shift_conflict({:overlapping_shift, index}), do: index
  defp shift_conflict(_), do: nil

  defp intervals(assigns) do
    ~H"""
    <fieldset>
      <legend>{@title}</legend>
      <div :for={{row, index} <- Enum.with_index(@rows)}>
        <div class="workdays-hours">
          <SaladUI.Label.label class="work-field"><span>{gettext("С")}</span><RitmicaWeb.WorkplaceControls.input type="time" name={"#{@field}[#{index}][from]"} value={row["from"]} required /></SaladUI.Label.label>
          <SaladUI.Label.label class="work-field"><span>{gettext("До")}</span><RitmicaWeb.WorkplaceControls.input type="time" name={"#{@field}[#{index}][to]"} value={row["to"]} required
            aria-invalid={if index == @conflict, do: "true"}
            aria-describedby={if index == @conflict, do: "staff-shift-conflict"} /></SaladUI.Label.label>
          <SaladUI.Button.button :if={@field == "breaks" || length(@rows) > 1} type="button" variant="outline" class="ritmica-dialog-close workdays-remove"
            aria-label={if @field == "breaks", do: gettext("Убрать перерыв"), else: gettext("Убрать интервал")}
            phx-click="remove_interval" phx-value-field={@field} phx-value-index={index} phx-target={@target}></SaladUI.Button.button>
        </div>
        <p :if={index == @conflict} id="staff-shift-conflict" role="alert" class="work-alert work-alert-error">
          {gettext("Эта смена пересекается с одной из предыдущих.")}
        </p>
      </div>
      <SaladUI.Button.button type="button" class="work-button work-outline" phx-click="add_interval" phx-value-field={@field} phx-target={@target}>
        {if @field == "breaks", do: gettext("+ Добавить перерыв"), else: gettext("+ Добавить интервал")}
      </SaladUI.Button.button>
    </fieldset>
    """
  end

  def minute_label(minute),
    do: Calendar.strftime(Time.add(~T[00:00:00], minute, :minute), "%H:%M")

  def slot_groups(slots, range) do
    from = minute(range["from"], 0)
    to = minute(range["to"], 1440)

    for {key, label, left, right} <- [
          {"morning", gettext("Утро"), 0, 720},
          {"daytime", gettext("День"), 720, 1080},
          {"evening", gettext("Вечер"), 1080, 1440}
        ],
        minutes = Enum.filter(slots, &(&1 >= max(from, left) and &1 < min(to, right))),
        minutes != [],
        do: {key, label, minutes}
  end

  def limit_online(minutes, slots, range) do
    visible =
      for {_, _, group} <- slot_groups(slots, range),
          minute <- group,
          into: MapSet.new(),
          do: minute

    MapSet.intersection(minutes, visible)
  end

  def valid_range?(range), do: match?({:ok, _}, range_bounds(range))

  def range_bounds(range) do
    from = minute(range["from"], if(range["from"] in ["", nil], do: 0))
    to = minute(range["to"], if(range["to"] in ["", nil], do: 1440))

    if is_integer(from) and is_integer(to) and from < to,
      do: {:ok, {from, to}},
      else: {:error, :invalid_workdays}
  end

  defp minute(value, fallback) when is_binary(value) or is_nil(value) do
    case Time.from_iso8601((value || "") <> ":00") do
      {:ok, time} -> time.hour * 60 + time.minute
      _ -> fallback
    end
  end

  defp minute(_, fallback), do: fallback
end
