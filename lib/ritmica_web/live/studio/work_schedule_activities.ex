defmodule RitmicaWeb.WorkScheduleActivities do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  alias Ritmica.Permissions
  alias Ritmica.Scheduling.{Calendar, Windows}
  alias RitmicaWeb.{GroupsLive, JournalPaths}

  def interval_label({from, to}, branch) do
    start = from |> DateTime.from_unix!(:microsecond) |> DateTime.shift_zone!(branch.time_zone)
    finish = to |> DateTime.from_unix!(:microsecond) |> DateTime.shift_zone!(branch.time_zone)
    Elixir.Calendar.strftime(start, "%H:%M") <> "–" <> Elixir.Calendar.strftime(finish, "%H:%M")
  end

  def blocks(entries) do
    entries
    |> Enum.reduce([], fn
      %{interval: {from, to}} = entry,
      [%{interval: {left, right}, entries: previous} = block | rest]
      when from <= right ->
        [%{block | interval: {left, max(right, to)}, entries: [entry | previous]} | rest]

      entry, previous ->
        [%{interval: entry.interval, entries: [entry]} | previous]
    end)
    |> Enum.reverse()
  end

  attr(:block, :map, required: true)
  attr(:label, :string, required: true)
  attr(:data, :map, required: true)
  attr(:person, :map, required: true)
  attr(:day, :any, required: true)

  def block(assigns) do
    %{data: data, day: day, person: person, block: block} = assigns
    id = "schedule-activities-#{person.id}-#{day}-#{elem(block.interval, 0)}"

    rows =
      for %{details: details} <- Enum.reverse(block.entries),
          link = activity_path(details, data, person),
          link do
        %{
          details: details,
          link: link,
          time: interval_label({us(details.starts_at), us(details.ends_at)}, data.branch),
          replacement: replacement_path(details, data, person)
        }
      end

    assigns = assign(assigns, id: id, rows: rows)

    ~H"""
    <span :if={@rows == []} class="schedule-actual-interval" data-kind="booked"
      title={gettext("Занят занятиями")}>{@label}</span>
    <div :if={@rows != []} class="schedule-activity" id={@id}>
      <SaladUI.Button.button id={@id <> "-trigger"} type="button" variant="outline"
        class="work-button work-outline schedule-actual-interval schedule-activity-trigger" data-kind="booked" data-activity-trigger
        aria-haspopup="dialog" aria-controls={@id <> "-details"} aria-expanded="false"
        aria-label={gettext("Занятия · %{person}, %{day} · %{time}", person: @person.name, day: @day, time: @label)}>
        {@label}
      </SaladUI.Button.button>
      <section id={@id <> "-details"} popover="auto" class="schedule-activity-details" data-activity-details
        role="dialog" aria-labelledby={@id <> "-title"}>
        <h3 id={@id <> "-title"}>{gettext("Занятия")}</h3>
        <ul class="schedule-activity-list">
          <li :for={row <- @rows} class="schedule-activity-row">
            <.link navigate={row.link} class="schedule-activity-link">
              <strong>{row.time}</strong>
              <span>{row.details.service}</span>
              <small>{gettext("Занято %{seats} · Свободно %{remaining}", seats: row.details.seats, remaining: row.details.remaining)}</small>
              <small>{if row.details.room, do: gettext("Зал %{room} · ", room: row.details.room)}{@data.branch.name}</small>
            </.link>
            <.link :if={row.replacement} navigate={row.replacement} class="work-button work-outline schedule-activity-replace">
              {gettext("Заменить исполнителя")}
            </.link>
          </li>
        </ul>
      </section>
    </div>
    """
  end

  defp activity_path(%{source: :visit, id: id} = details, data, person) do
    if Permissions.available?(data.org, :journal),
      do: JournalPaths.visit_path(data.org.id, id, visit_params(details, data, person))
  end

  defp activity_path(%{source: kind, id: id} = details, data, _person) do
    if GroupsLive.available?(data.org, kind) do
      GroupsLive.session_path(
        data.org.id,
        data.branch.id,
        id,
        %{"day" => day(details, data)},
        kind
      )
    end
  end

  defp replacement_path(%{replaceable?: true} = details, data, person) do
    if DateTime.after?(details.starts_at, data.now),
      do: replacement_editor(details, data, person)
  end

  defp replacement_path(_, _, _), do: nil

  defp replacement_editor(%{source: :visit, id: id} = details, data, person) do
    if Permissions.available?(data.org, :reschedule) do
      params = Map.put(visit_params(details, data, person), "visit_action", "move")
      JournalPaths.visit_path(data.org.id, id, params)
    end
  end

  defp replacement_editor(%{source: :group, id: id, series: series} = details, data, _person) do
    if Windows.can_place_groups?(data.org) and Permissions.available?(data.org, :catalog) and
         Permissions.available?(data.org, :journal) do
      GroupsLive.path(data.org.id, data.branch.id, %{
        "day" => day(details, data),
        "series" => series,
        "replace_session" => id
      }) <> "#group-replacement"
    end
  end

  defp replacement_editor(_, _, _), do: nil

  defp visit_params(details, data, person),
    do: %{"day" => day(details, data), "staff" => to_string(person.id), "view" => "day"}

  defp day(details, data), do: Calendar.local_date(details.starts_at, data.branch)
  defp us(instant), do: DateTime.to_unix(instant, :microsecond)
end
