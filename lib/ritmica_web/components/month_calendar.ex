defmodule RitmicaWeb.MonthCalendar do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:month, :any, required: true)
  attr(:target, :any, required: true)
  attr(:days, :any, required: true)
  attr(:working, :any, default: MapSet.new())
  attr(:mode, :atom, default: :choose)
  attr(:min_date, :any, default: nil)

  def calendar(assigns) do
    ~H"""
    <div class="workdays-month">
      <div>
        <SaladUI.Button.button type="button" aria-label={gettext("Предыдущий месяц")} phx-click="month" phx-value-by="-1" phx-target={@target}
          disabled={previous_disabled?(@month, @min_date, 1)}>‹</SaladUI.Button.button>
        <span>{month_name(@month)}</span>
        <SaladUI.Button.button type="button" aria-label={gettext("Следующий месяц")} phx-click="month" phx-value-by="1" phx-target={@target}>›</SaladUI.Button.button>
      </div>
      <div>
        <SaladUI.Button.button type="button" aria-label={gettext("Предыдущий год")} phx-click="month" phx-value-by="-12" phx-target={@target}
          disabled={previous_disabled?(@month, @min_date, 12)}>‹</SaladUI.Button.button>
        <span>{@month.year}</span>
        <SaladUI.Button.button type="button" aria-label={gettext("Следующий год")} phx-click="month" phx-value-by="12" phx-target={@target}>›</SaladUI.Button.button>
      </div>
    </div>
    <div class="workdays-grid">
      <small :for={label <- [gettext("Пн"), gettext("Вт"), gettext("Ср"), gettext("Чт"), gettext("Пт"), gettext("Сб"), gettext("Вс")]}>{label}</small>
      <SaladUI.Button.button :for={date <- Date.range(Date.beginning_of_week(@month), Date.end_of_week(Date.end_of_month(@month)))}
        type="button" aria-label={RitmicaWeb.Values.date_label(date)} aria-pressed={to_string(MapSet.member?(@days, date))}
        data-working={MapSet.member?(@working, date)}
        disabled={date.month != @month.month ||
          (@min_date && Date.before?(date, @min_date)) ||
          (@mode != :choose && MapSet.member?(@working, date) != (@mode == :remove))}
        phx-click="day" phx-value-date={date} phx-target={@target}>{date.day}</SaladUI.Button.button>
    </div>
    <p :if={@mode == :remove} class="staff-working-legend">{gettext("Рабочий день")}</p>
    """
  end

  defp previous_disabled?(_, nil, _), do: false

  defp previous_disabled?(month, min_date, months),
    do: Date.before?(Date.shift(month, month: -months), Date.beginning_of_month(min_date))

  defp month_name(month), do: Enum.at(localized_months(), month.month - 1)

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
end
