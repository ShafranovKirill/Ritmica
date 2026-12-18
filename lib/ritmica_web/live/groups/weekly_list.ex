defmodule RitmicaWeb.GroupsLive.WeeklyList do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component
  import RitmicaWeb.AdminFields, only: [field: 1]
  import RitmicaWeb.GroupsLive.Workspace, only: [local: 2]

  alias Phoenix.LiveView.JS
  alias RitmicaWeb.GroupNavigation

  embed_templates("weekly_list.html")
  embed_templates("schedules.html")

  defp personal_customer(assigns) do
    clients = Enum.uniq_by(assigns.row.guests, & &1.customer_id)
    assigns = assign(assigns, guest: List.first(clients), multiple: length(clients) > 1)

    ~H"""
      <.link :if={!@multiple && @guest} id={"schedule-visit-#{@guest.id}"}
        patch={RitmicaWeb.ScheduleDrawer.path(GroupNavigation.drawer_base(@data, %{}), :visit, @guest.id)}
        class="work-inline-link" title={gettext("К записи")}>{@guest.name}</.link>
      <span :if={@multiple}>{gettext("Несколько клиентов")}</span>
      <span :if={!@guest} class="personal-schedule-available">{gettext("Свободно")}</span>
      <small :if={!@multiple && @guest && @guest.phone} class="work-hint">{@guest.phone}</small>
      <SaladUI.Badge.badge :if={@row.payment_status} class="work-badge personal-payment-status" data-payment={@row.payment_status}>
        <span class="work-sr-only">{gettext("Оплата")}</span>{payment_label(@row.payment_status)}
      </SaladUI.Badge.badge>
    """
  end

  defp filter_summary(data, filters) do
    trainer = Enum.find(data.trainers, &(&1.id == filters[:trainer_id]))
    space = Enum.find(data.spaces, &(&1.id == filters[:space_id]))

    [trainer && trainer.name, space && space.name, filters[:customer]]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp summarize(entries) do
    case entries do
      [] -> "—"
      [first] -> first
      [first, second] -> first <> ", " <> second
      [first, second | rest] -> first <> ", " <> second <> " +#{length(rest)}"
    end
  end

  defp week_label(days) do
    labels = ~w(Пн Вт Ср Чт Пт Сб Вс)
    days |> Enum.sort() |> Enum.map_join(", ", &Enum.at(labels, &1 - 1))
  end

  attr(:first, :any, required: true)
  attr(:last, :any, required: true)
  attr(:branch, :map, required: true)

  defp schedule_period(assigns) do
    first = DateTime.to_date(DateTime.shift_zone!(assigns.first, assigns.branch.time_zone))
    last = DateTime.to_date(DateTime.shift_zone!(assigns.last, assigns.branch.time_zone))
    assigns = assign(assigns, first_date: first, last_date: last)

    ~H"""
    <span class="personal-schedule-range work-hint">
      <span class="work-sr-only">{gettext("Период")}</span>
      <time :if={@first_date != @last_date} datetime={Date.to_iso8601(@first_date)}>{Calendar.strftime(@first_date, if(@first_date.year == @last_date.year, do: "%d.%m", else: "%d.%m.%Y"))}</time><span :if={@first_date != @last_date}> – </span>
      <time datetime={Date.to_iso8601(@last_date)}>{Calendar.strftime(@last_date, "%d.%m.%Y")}</time>
    </span>
    """
  end

  defp payment_label(:paid), do: gettext("Оплачено")
  defp payment_label(:partial), do: gettext("Частично оплачено")
  defp payment_label(:unpaid), do: gettext("Не оплачено")
  defp payment_label(:pending), do: gettext("Ожидает оплаты")
  defp payment_label(:free), do: gettext("Без оплаты")

  defp schedule_actions do
    [
      {"copy", gettext("Копировать расписание"), "copy"},
      {"edit", gettext("Редактировать расписание"), "pencil"},
      {"delete", gettext("Удалить расписание"), "trash-2"}
    ]
  end

  defp schedule_history_path(data, id) do
    RitmicaWeb.OperationsNavigation.path(data.org.id, :audit, data.branch.id, %{
      "subject_type" => "class_series",
      "subject" => id,
      "all_dates" => "1"
    })
  end

  defp schedule_action_path(data, id, "edit"),
    do: GroupNavigation.series_path(data, id, %{"series_section" => "settings"})

  defp schedule_action_path(data, id, action) do
    params =
      if action == "delete",
        do: %{"delete" => id, "day" => data.day},
        else: %{"schedule" => action, "source" => id, "day" => data.day}

    GroupNavigation.schedule_path(data, params)
  end

  attr(:data, :map, required: true)
  def list(assigns), do: weekly_list(assigns)
end
