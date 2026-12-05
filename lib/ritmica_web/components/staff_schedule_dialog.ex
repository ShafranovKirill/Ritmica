defmodule RitmicaWeb.StaffScheduleDialog do
  @moduledoc false
  use Phoenix.Component

  alias RitmicaWeb.AdminFields

  @months ~w(Январь Февраль Март Апрель Май Июнь Июль Август Сентябрь Октябрь Ноябрь Декабрь)

  def label(person), do: Map.get(person, :position) || Map.get(person, :specialization)

  def title(:edit), do: "Изменить рабочее время"
  def title(:cancel), do: "Отмена рабочего дня"
  def title(:add), do: "Добавить рабочие дни"
  def title(:remove), do: "Убрать рабочие дни"
  def title(:online), do: "Время для онлайн-записи"

  def dialog(assigns) do
    ~H"""
    <dialog open id="staff-schedule-dialog" phx-hook="GroupSheet" class="work-card journal-sale-dialog staff-schedule-dialog"
      aria-labelledby="staff-schedule-title" data-return-focus={@trigger}>
      <header class="staff-dialog-heading">
        <div>
          <h2 id="staff-schedule-title">{title(@mode)}</h2>
          <time :if={@mode in [:edit, :cancel, :online]} datetime={Date.to_iso8601(@day)}>{Calendar.strftime(@day, "%d.%m.%Y")}</time>
        </div>
        <button type="button" aria-label="Закрыть" data-group-close class="journal-control journal-icon-control"
          phx-click="close" phx-target={@target}>×</button>
      </header>

      <div class="staff-dialog-person">
        <span aria-hidden="true">{AdminFields.initials(@person.name)}</span>
        <div><strong>{@person.name}</strong><small>{label(@person) || "Без должности"}</small></div>
      </div>

      <form phx-submit="save" phx-change="change" phx-target={@target} class="staff-dialog-form">
        <p :if={@mode in [:cancel, :remove]} class="work-hint">
          {if @mode == :cancel, do: "Рабочий день сотрудника будет отменён.", else: "Выберите рабочие дни, которые хотите убрать."}
          Записи за это время сначала нужно перенести на другое время или к другому сотруднику.
        </p>

        <.calendar :if={@mode in [:add, :remove]} month={@month} target={@target} days={@days} working={@working} mode={@mode} />

        <div :if={@mode in [:edit, :add]} class="staff-dialog-fields">
          <.intervals title="Рабочее время" field="shifts" rows={@shifts} target={@target} conflict={shift_conflict(@error)} />
          <.intervals title="Перерывы" field="breaks" rows={@breaks} target={@target} conflict={nil} />
        </div>

        <div :if={@mode == :online} class="staff-dialog-fields">
          <div role="group" aria-label="Время для записи онлайн">
            <p>Время для записи онлайн</p>
            <div class="workdays-hours">
              <label class="work-field"><span>С</span><input type="time" name="range[from]" value={@range["from"]} /></label>
              <label class="work-field"><span>До</span><input type="time" name="range[to]" value={@range["to"]} /></label>
            </div>
          </div>
          <p :if={@slots == []} class="work-hint">В этот день у сотрудника нет рабочих часов.</p>
          <fieldset :for={{key, label, minutes} <- slot_groups(@slots, @range)} class="staff-slot-group">
            <legend>{label} ({Enum.count(minutes, &MapSet.member?(@online, &1))} из {length(minutes)})</legend>
            <button type="button" class="work-button work-outline" phx-click="slot_group" phx-value-key={key} phx-target={@target}>
              {if Enum.all?(minutes, &MapSet.member?(@online, &1)), do: "Снять выбор", else: "Выбрать все"}
            </button>
            <div class="staff-slot-grid">
              <button :for={minute <- minutes} type="button" aria-pressed={to_string(MapSet.member?(@online, minute))}
                phx-click="slot" phx-value-minute={minute} phx-target={@target}>{minute_label(minute)}</button>
            </div>
          </fieldset>
        </div>

        <p :if={is_binary(@error)} role="alert" class="work-alert work-alert-error">{@error}</p>
        <footer class="staff-dialog-footer">
          <button :if={@mode == :online} type="button" class="work-button work-outline" phx-click="reset" phx-target={@target}>Сбросить изменения</button>
          <button type="button" class="work-button work-outline" phx-click="close" phx-target={@target}>Отмена</button>
          <button class={["work-button", if(@mode == :cancel, do: "work-danger", else: "work-primary")]}
            disabled={(@mode in [:add, :remove] && MapSet.size(@days) == 0) || (@mode == :online && @slots == [])}
            phx-disable-with="Сохраняем…">
            {case @mode do
              :cancel -> "Подтвердить отмену"
              :edit -> "Изменить"
              _ -> "Сохранить"
            end}
          </button>
        </footer>
      </form>
    </dialog>
    """
  end

  defp calendar(assigns) do
    ~H"""
    <div class="workdays-month">
      <div>
        <button type="button" aria-label="Предыдущий месяц" phx-click="month" phx-value-by="-1" phx-target={@target}>‹</button>
        <span>{month_name(@month)}</span>
        <button type="button" aria-label="Следующий месяц" phx-click="month" phx-value-by="1" phx-target={@target}>›</button>
      </div>
      <div>
        <button type="button" aria-label="Предыдущий год" phx-click="month" phx-value-by="-12" phx-target={@target}>‹</button>
        <span>{@month.year}</span>
        <button type="button" aria-label="Следующий год" phx-click="month" phx-value-by="12" phx-target={@target}>›</button>
      </div>
    </div>
    <div class="workdays-grid">
      <small :for={label <- ~w(Пн Вт Ср Чт Пт Сб Вс)}>{label}</small>
      <button :for={date <- Date.range(Date.beginning_of_week(@month), Date.end_of_week(Date.end_of_month(@month)))}
        type="button" aria-label={Date.to_iso8601(date)} aria-pressed={to_string(MapSet.member?(@days, date))}
        data-working={MapSet.member?(@working, date)}
        disabled={date.month != @month.month || (MapSet.member?(@working, date) != (@mode == :remove))}
        phx-click="day" phx-value-date={date} phx-target={@target}>{date.day}</button>
    </div>
    <p :if={@mode == :remove} class="staff-working-legend">Рабочий день</p>
    """
  end

  defp month_name(month), do: Enum.at(@months, month.month - 1)

  defp shift_conflict({:overlapping_shift, index}), do: index
  defp shift_conflict(_), do: nil

  defp intervals(assigns) do
    ~H"""
    <fieldset>
      <legend>{@title}</legend>
      <div :for={{row, index} <- Enum.with_index(@rows)}>
        <div class="workdays-hours">
          <label class="work-field"><span>С</span><input type="time" name={"#{@field}[#{index}][from]"} value={row["from"]} required /></label>
          <label class="work-field"><span>До</span><input type="time" name={"#{@field}[#{index}][to]"} value={row["to"]} required
            aria-invalid={if index == @conflict, do: "true"}
            aria-describedby={if index == @conflict, do: "staff-shift-conflict"} /></label>
          <button :if={@field == "breaks" || length(@rows) > 1} type="button" class="journal-control journal-icon-control"
            aria-label={if @field == "breaks", do: "Убрать перерыв", else: "Убрать интервал"}
            phx-click="remove_interval" phx-value-field={@field} phx-value-index={index} phx-target={@target}>×</button>
        </div>
        <p :if={index == @conflict} id="staff-shift-conflict" role="alert" class="work-alert work-alert-error">
          Эта смена пересекается с одной из предыдущих.
        </p>
      </div>
      <button type="button" class="work-button work-outline" phx-click="add_interval" phx-value-field={@field} phx-target={@target}>
        {if @field == "breaks", do: "+ Добавить перерыв", else: "+ Добавить интервал"}
      </button>
    </fieldset>
    """
  end

  def minute_label(minute),
    do: Calendar.strftime(Time.add(~T[00:00:00], minute, :minute), "%H:%M")

  def slot_groups(slots, range) do
    from = minute(range["from"], 0)
    to = minute(range["to"], 1440)

    for {key, label, left, right} <- [
          {"morning", "Утро", 0, 720},
          {"daytime", "День", 720, 1080},
          {"evening", "Вечер", 1080, 1440}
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
