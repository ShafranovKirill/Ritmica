defmodule RitmicaWeb.WorkScheduleActivities do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  alias Ritmica.Permissions
  alias Ritmica.WindowAccess
  alias RitmicaWeb.{GroupNavigation, ScheduleDrawer}

  def interval_label({from, to}, branch) do
    Enum.map_join([from, to], "–", &local_time(&1, branch))
  end

  defp local_time(instant, branch) do
    instant
    |> DateTime.from_unix!(:microsecond)
    |> DateTime.shift_zone!(branch.time_zone)
    |> Elixir.Calendar.strftime("%H:%M")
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
  attr(:drawer_base, :string, required: true)

  def block(assigns) do
    %{data: data, day: day, person: person, block: block} = assigns
    id = "schedule-activities-#{person.id}-#{day}-#{elem(block.interval, 0)}"

    rows =
      for %{details: details} <- Enum.reverse(block.entries),
          link = activity_path(details, data, assigns.drawer_base, id <> "-trigger"),
          link do
        %{
          details: details,
          link: link,
          time: interval_label({us(details.starts_at), us(details.ends_at)}, data.branch),
          replacement: replacement_path(details, data, assigns.drawer_base, id <> "-trigger")
        }
      end

    {from, to} = block.interval

    assigns =
      assign(assigns,
        id: id,
        rows: rows,
        direct: if(match?([_], block.entries) && match?([_], rows), do: hd(rows)),
        start: local_time(from, data.branch),
        finish: local_time(to, data.branch)
      )

    ~H"""
    <span :if={@rows == []} class="schedule-actual-interval" data-kind="booked"
      title={gettext("Занят занятиями · %{time}", time: @label)}>
      <span class="work-sr-only">{@label}</span>
      <.interval_times start={@start} finish={@finish} />
    </span>
    <.link :if={@direct} id={@id <> "-trigger"} patch={@direct.link}
      class="work-button work-outline schedule-actual-interval schedule-activity-trigger schedule-activity-direct"
      data-kind="booked" title={@direct.details.service <> " · " <> (@direct.details.space.name || gettext("Не указано"))}
      aria-label={gettext("%{service} · %{person}, %{day} · %{time}", service: @direct.details.service, person: @person.name, day: @day, time: @label)}>
      <.interval_times start={@start} finish={@finish} />
    </.link>
    <div :if={@rows != [] && !@direct} class="schedule-activity" id={@id}>
      <SaladUI.Button.button id={@id <> "-trigger"} type="button" variant="outline"
        class="work-button work-outline schedule-actual-interval schedule-activity-trigger" data-kind="booked" data-activity-trigger
        aria-haspopup="dialog" aria-controls={@id <> "-details"} aria-expanded="false"
        aria-label={gettext("Занятия · %{person}, %{day} · %{time}", person: @person.name, day: @day, time: @label)}>
        <.interval_times start={@start} finish={@finish} />
      </SaladUI.Button.button>
      <section id={@id <> "-details"} popover="auto" class="schedule-activity-details" data-activity-details
        role="dialog" aria-labelledby={@id <> "-title"}>
        <div class="schedule-activity-body">
          <h3 id={@id <> "-title"}>{gettext("Занятия")}</h3>
          <ul class="schedule-activity-list">
            <li :for={row <- @rows} class="schedule-activity-row">
              <.link patch={row.link} class="schedule-activity-link">
                <span class="schedule-activity-time">{row.time}</span>
                <span class="schedule-activity-service">{row.details.service}</span>
                <small class="schedule-activity-seats">
                  <RitmicaWeb.JournalComponents.journal_icon name="users-round" />
                  {gettext("Занято %{seats} · Свободно %{remaining}", seats: row.details.seats, remaining: row.details.remaining)}
                </small>
                <small><RitmicaWeb.SpaceField.label space={row.details.space.name && row.details.space} /> · {@data.branch.name}</small>
              </.link>
              <.link :if={row.replacement} patch={row.replacement} class="work-button work-outline schedule-activity-replace">
                {gettext("Заменить исполнителя")}
              </.link>
            </li>
          </ul>
        </div>
      </section>
    </div>
    """
  end

  attr(:start, :string, required: true)
  attr(:finish, :string, required: true)

  defp interval_times(assigns) do
    ~H"""
    <time datetime={@start} aria-hidden="true">{@start}</time>
    <time datetime={@finish} aria-hidden="true">{@finish}</time>
    """
  end

  defp activity_path(%{source: :visit, id: id}, data, base, trigger) do
    if Permissions.available?(data.org, :journal),
      do: ScheduleDrawer.path(base, :visit, id, %{"record_focus" => trigger})
  end

  defp activity_path(%{source: kind, id: id}, data, base, trigger) do
    if GroupNavigation.available?(data.org, kind) do
      ScheduleDrawer.path(base, kind, id, %{"record_focus" => trigger})
    end
  end

  defp replacement_path(%{replaceable?: true} = details, data, base, trigger) do
    if DateTime.after?(details.starts_at, data.now),
      do: replacement_editor(details, data, base, trigger)
  end

  defp replacement_path(_, _, _, _), do: nil

  defp replacement_editor(%{source: :visit, id: id}, data, base, trigger) do
    if Permissions.available?(data.org, :reschedule) do
      ScheduleDrawer.path(base, :visit, id, %{"visit_action" => "move", "record_focus" => trigger})
    end
  end

  defp replacement_editor(%{source: :group, id: id}, data, base, trigger) do
    if WindowAccess.can_place_groups?(data.org) and Permissions.available?(data.org, :catalog) and
         Permissions.available?(data.org, :journal) do
      ScheduleDrawer.path(base, :group, id, %{"record_edit" => "1", "record_focus" => trigger})
    end
  end

  defp replacement_editor(_, _, _, _), do: nil
  defp us(instant), do: DateTime.to_unix(instant, :microsecond)
end
