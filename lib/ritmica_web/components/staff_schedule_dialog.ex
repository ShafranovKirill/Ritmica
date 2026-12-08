defmodule RitmicaWeb.StaffScheduleDialog do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  defp localized_months(),
    do: [
      gettext("Январь"),
      gettext("Февраль"),
      gettext("Март"),
      gettext("Апрель"),
      gettext("Май"),
      gettext("Июнь"),
      gettext("Июль"),
      gettext("Август"),
      gettext("Сентябрь"),
      gettext("Октябрь"),
      gettext("Ноябрь"),
      gettext("Декабрь")
    ]

  def label(person), do: Map.get(person, :position) || Map.get(person, :specialization)

  def title(:edit), do: gettext("Изменить рабочее время")
  def title(:cancel), do: gettext("Отмена рабочего дня")
  def title(:add_day), do: gettext("Добавить рабочий день")
  def title(:add), do: gettext("Добавить рабочие дни")
  def title(:remove), do: gettext("Убрать рабочие дни")
  def title(:online), do: gettext("Время для онлайн-записи")

  def dialog(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog open id="staff-schedule-dialog" phx-hook="GroupSheet" class="work-card journal-sale-dialog staff-schedule-dialog"
      aria-labelledby="staff-schedule-title" data-return-focus={@trigger}>
      <header class="staff-dialog-heading">
        <div>
          <h2 id="staff-schedule-title">{title(@mode)}</h2>
          <time :if={@mode in [:edit, :add_day, :cancel, :online]} datetime={Date.to_iso8601(@day)}>{Calendar.strftime(@day, "%d.%m.%Y")}</time>
        </div>
        <SaladUI.Button.button type="button" aria-label={gettext("Закрыть")} data-group-close class="ritmica-dialog-close"
          phx-click="close" phx-target={@target}></SaladUI.Button.button>
      </header>

      <div class="staff-dialog-person">
        <RitmicaWeb.StaffAvatar.avatar name={@person.name} photo={Map.get(@person, :thumbnail_data)} size={:medium} />
        <div><strong>{@person.name}</strong><small>{label(@person) || gettext("Без должности")}</small></div>
      </div>

      <form phx-submit="save" phx-change="change" phx-target={@target} class="staff-dialog-form">
        <p :if={@mode in [:cancel, :remove]} class="work-hint">
          {if @mode == :cancel, do: gettext("Рабочий день сотрудника будет отменён."), else: gettext("Выберите рабочие дни, которые хотите убрать.")}
          {gettext("Записи за это время сначала нужно перенести на другое время или к другому сотруднику.")}
        </p>

        <.calendar :if={@mode in [:add, :remove]} month={@month} target={@target} days={@days} working={@working} mode={@mode} />

        <div :if={@mode in [:edit, :add, :add_day]} class="staff-dialog-fields">
          <.intervals title={gettext("Рабочее время")} field="shifts" rows={@shifts} target={@target} conflict={shift_conflict(@error)} />
          <.intervals title={gettext("Перерывы")} field="breaks" rows={@breaks} target={@target} conflict={nil} />
        </div>

        <div :if={@mode == :online} class="staff-dialog-fields">
          <div role="group" aria-label={gettext("Время для записи онлайн")}>
            <p>{gettext("Время для записи онлайн")}</p>
            <div class="workdays-hours">
              <SaladUI.Label.label class="work-field"><span>{gettext("С")}</span><SaladUI.Input.input type="time" name="range[from]" value={@range["from"]} /></SaladUI.Label.label>
              <SaladUI.Label.label class="work-field"><span>{gettext("До")}</span><SaladUI.Input.input type="time" name="range[to]" value={@range["to"]} /></SaladUI.Label.label>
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
          <SaladUI.Button.button class={["work-button", if(@mode == :cancel, do: "work-danger", else: "work-primary")]}
            disabled={(@mode in [:add, :remove] && MapSet.size(@days) == 0) || (@mode == :online && @slots == [])}
            phx-disable-with={gettext("Сохраняем…")}>
            {case @mode do
              :cancel -> gettext("Подтвердить отмену")
              :edit -> gettext("Изменить")
              _ -> gettext("Сохранить")
            end}
          </SaladUI.Button.button>
        </footer>
      </form>
    </RitmicaWeb.WorkplaceControls.dialog>
    """
  end

  defp calendar(assigns) do
    ~H"""
    <div class="workdays-month">
      <div>
        <SaladUI.Button.button type="button" aria-label={gettext("Предыдущий месяц")} phx-click="month" phx-value-by="-1" phx-target={@target}>‹</SaladUI.Button.button>
        <span>{month_name(@month)}</span>
        <SaladUI.Button.button type="button" aria-label={gettext("Следующий месяц")} phx-click="month" phx-value-by="1" phx-target={@target}>›</SaladUI.Button.button>
      </div>
      <div>
        <SaladUI.Button.button type="button" aria-label={gettext("Предыдущий год")} phx-click="month" phx-value-by="-12" phx-target={@target}>‹</SaladUI.Button.button>
        <span>{@month.year}</span>
        <SaladUI.Button.button type="button" aria-label={gettext("Следующий год")} phx-click="month" phx-value-by="12" phx-target={@target}>›</SaladUI.Button.button>
      </div>
    </div>
    <div class="workdays-grid">
      <small :for={label <- [gettext("Пн"), gettext("Вт"), gettext("Ср"), gettext("Чт"), gettext("Пт"), gettext("Сб"), gettext("Вс")]}>{label}</small>
      <SaladUI.Button.button :for={date <- Date.range(Date.beginning_of_week(@month), Date.end_of_week(Date.end_of_month(@month)))}
        type="button" aria-label={Date.to_iso8601(date)} aria-pressed={to_string(MapSet.member?(@days, date))}
        data-working={MapSet.member?(@working, date)}
        disabled={date.month != @month.month || (MapSet.member?(@working, date) != (@mode == :remove))}
        phx-click="day" phx-value-date={date} phx-target={@target}>{date.day}</SaladUI.Button.button>
    </div>
    <p :if={@mode == :remove} class="staff-working-legend">{gettext("Рабочий день")}</p>
    """
  end

  defp month_name(month), do: Enum.at(localized_months(), month.month - 1)

  defp shift_conflict({:overlapping_shift, index}), do: index
  defp shift_conflict(_), do: nil

  defp intervals(assigns) do
    ~H"""
    <fieldset>
      <legend>{@title}</legend>
      <div :for={{row, index} <- Enum.with_index(@rows)}>
        <div class="workdays-hours">
          <SaladUI.Label.label class="work-field"><span>{gettext("С")}</span><SaladUI.Input.input type="time" name={"#{@field}[#{index}][from]"} value={row["from"]} required /></SaladUI.Label.label>
          <SaladUI.Label.label class="work-field"><span>{gettext("До")}</span><SaladUI.Input.input type="time" name={"#{@field}[#{index}][to]"} value={row["to"]} required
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
