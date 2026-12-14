defmodule RitmicaWeb.GroupsLive.WeeklyList do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component
  import RitmicaWeb.AdminFields, only: [field: 1]
  import RitmicaWeb.GroupsLive.Workspace, only: [local: 2, local: 3]

  alias RitmicaWeb.GroupsLive

  embed_templates("weekly_list.html")
  embed_templates("schedules.html")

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

  defp schedule_actions do
    [
      {"copy", gettext("Копировать расписание"), "copy"},
      {"edit", gettext("Редактировать расписание"), "pencil"},
      {"delete", gettext("Удалить расписание"), "trash-2"}
    ]
  end

  defp schedule_history_path(data, id) do
    RitmicaWeb.OperationsLive.path(data.org.id, :audit, data.branch.id, %{
      "subject_type" => "class_series",
      "subject" => id,
      "all_dates" => "1"
    })
  end

  defp schedule_action_path(data, id, action) do
    params =
      if action == "delete",
        do: %{"delete" => id, "day" => data.day},
        else: %{"schedule" => action, "source" => id, "day" => data.day}

    GroupsLive.path(data.org.id, data.branch.id, params)
  end

  attr(:data, :map, required: true)
  def list(assigns), do: weekly_list(assigns)
end
