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
      <RitmicaWeb.TableLinks.entity :if={!@multiple && @guest} kind={:customer} org={@data.org}
        branch={@guest.branch_id} id={@guest.customer_id} label={@guest.name}
        link_id={"series-client-#{@row.series.id}"}
        patch={GroupNavigation.schedule_path(@data, %{"day" => @data.day, "client" => @guest.customer_id,
          "client_branch" => @guest.branch_id, "origin_series" => @row.series.id})} />
      <span :if={@multiple}>{gettext("Несколько клиентов")}</span>
      <span :if={!@guest} class="personal-schedule-available">{gettext("Свободно")}</span>
      <small :if={!@multiple && @guest && @guest.phone} class="work-hint">{@guest.phone}</small>
    """
  end

  defp schedule_staff(assigns) do
    people = Enum.filter(assigns.data.trainers, &(&1.id in assigns.row.trainer_ids))

    assigns =
      assign(assigns,
        people: people,
        allowed: Ritmica.Permissions.available?(assigns.data.org, :catalog)
      )

    ~H"""
    <%= for {person, index} <- Enum.with_index(@people) do %>
      <span :if={index > 0}>, </span>
      <.link :if={@allowed} class="table-entity-link" aria-haspopup="dialog"
        id={"series-staff-#{@row.series.id}-#{person.id}"}
        patch={GroupNavigation.schedule_path(@data, %{"day" => @data.day, "staff" => person.id, "origin_series" => @row.series.id})}>{person.name}</.link>
      <span :if={!@allowed}>{person.name}</span>
    <% end %>
    """
  end

  defp filter_summary(data, filters) do
    trainer = Enum.find(data.trainers, &(&1.id == filters[:trainer_id]))
    space = Enum.find(data.spaces, &(&1.id == filters[:space_id]))

    [trainer && trainer.name, space && space.name]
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

  defp schedule_actions do
    [
      {"edit", gettext("Изменить расписание"), "pencil"},
      {"copy", gettext("Копировать расписание"), "copy"},
      {"delete", gettext("Удалить расписание"), "trash-2"}
    ]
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
