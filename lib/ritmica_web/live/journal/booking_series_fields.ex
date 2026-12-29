defmodule RitmicaWeb.BookingSeriesFields do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.AdminFields
  alias Ritmica.Organizations.BranchTime, as: Calendar
  alias Ritmica.Scheduling.SeriesPlan

  attr(:form, :map, required: true)
  attr(:shared_settings?, :boolean, default: true)
  attr(:templates, :list, default: [])
  attr(:target, :any, required: true)
  attr(:branch, :map, required: true)
  attr(:start_day, :any, default: nil)

  def panel(assigns) do
    enabled = assigns.form["series_enabled"] in ["true", "on", true]
    frequency = assigns.form["series_frequency"] || "day"

    assigns =
      assign(assigns,
        enabled: enabled,
        frequency: frequency,
        weekdays:
          Enum.with_index(
            [
              gettext("Пн"),
              gettext("Вт"),
              gettext("Ср"),
              gettext("Чт"),
              gettext("Пт"),
              gettext("Сб"),
              gettext("Вс")
            ],
            1
          ),
        selected: SeriesPlan.selected_weekdays(assigns.form, assigns.start_day),
        preview: preview(assigns.branch, assigns.form, enabled),
        gap_unit:
          %{
            "day" => gettext("дн."),
            "week" => gettext("нед."),
            "month" => gettext("мес.")
          }[frequency],
        template_options: [
          {gettext("Новый шаблон"), "new"} | Enum.map(assigns.templates, &{&1.name, &1.id})
        ]
      )

    ~H"""
    <div class="admin-stack">
      <SaladUI.Label.label class="appointment-repeat-control">
        <RitmicaWeb.WorkplaceControls.checkbox name="entry[series_enabled]" value="true" checked={@enabled} />
        <span>{gettext("Повторять запись")}</span>
      </SaladUI.Label.label>
      <fieldset class="appointment-stack appointment-series" hidden={!@enabled} disabled={!@enabled}>
      <AdminFields.field type="select" name="entry[series_template]" label={gettext("Шаблон")}
        value={@form["series_template"] || "new"} options={@template_options} />
      <SaladUI.Label.label :if={@shared_settings?} class="work-field">
        <span>{gettext("Название шаблона")}</span>
        <RitmicaWeb.WorkplaceControls.input name="entry[series_name]" placeholder={gettext("Введите название шаблона")} maxlength="100" value={@form["series_name"]} />
      </SaladUI.Label.label>
      <div class="booking-clock">
        <AdminFields.field type="select" name="entry[series_frequency]" label={gettext("Повторение")} value={@frequency}
          options={[{gettext("Ежедневно"), "day"}, {gettext("Еженедельно"), "week"}, {gettext("Ежемесячно"), "month"}]} />
        <AdminFields.field type="number" name="entry[series_gap]" label={gettext("Пропускать")} unit={@gap_unit}
          min="0" max="364" value={@form["series_gap"] || "0"} />
      </div>
      <div :if={@frequency == "week"} class="appointment-stack">
        <div id="booking-series-weekday-label" class="work-hint">{gettext("Дни недели")}</div>
        <div class="appointment-weekdays" role="group" aria-labelledby="booking-series-weekday-label">
          <SaladUI.Button.button :for={{label, day} <- @weekdays} type="button" class="work-button work-outline"
            phx-click="series-weekday" phx-target={@target} phx-value-day={day} aria-pressed={to_string(day in @selected)}>
            {label}
          </SaladUI.Button.button>
        </div>
        <input :for={day <- form_days(@form["series_weekdays"])} type="hidden" name="entry[series_weekdays][]" value={day} />
      </div>
      <SaladUI.Button.button :if={@shared_settings?} type="button" class="work-button work-outline" phx-click="save-series-template" phx-target={@target}>
        {gettext("Сохранить шаблон")}
      </SaladUI.Button.button>
      <div class="booking-clock">
        <AdminFields.field type="date" name="entry[series_day]" label={gettext("Дата начала")} value={@form["series_day"] || @form["day"]} />
        <AdminFields.field type="time" name="entry[series_time]" label={gettext("Время")} value={@form["series_time"] || @form["time"]} />
        <AdminFields.field type="select" name="entry[series_end]" label={gettext("Окончание")} value={@form["series_end"] || "count"}
          options={[{gettext("По числу повторов"), "count"}, {gettext("По дату включительно"), "date"}]} />
        <AdminFields.field :if={@form["series_end"] != "date"} type="number" name="entry[series_count]" unit={gettext("шт.")} label={gettext("Количество повторов")}
          min="1" max="103" value={@form["series_count"] || "1"} />
        <AdminFields.field :if={@form["series_end"] == "date"} type="date" name="entry[series_until]" label={gettext("Дата окончания")}
          min={@form["series_day"] || @form["day"]} value={@form["series_until"]} />
      </div>
      <div :if={@preview} class="appointment-series-preview" aria-live="polite">
        <%= case @preview do %>
          <% {:ok, count, dates} -> %>
            <strong>{gettext("Дополнительных записей с этим клиентом: %{count}", count: count)}</strong>
            <span>{dates}</span>
          <% :invalid -> %>
            <span>{gettext("Выберите дни, дату начала и окончание повторения.")}</span>
        <% end %>
      </div>
      </fieldset>
    </div>
    """
  end

  defp form_days(nil), do: []
  defp form_days([]), do: [""]
  defp form_days(days), do: Enum.filter(List.wrap(days), &(is_integer(&1) or is_binary(&1)))

  defp preview(_, _, false), do: nil

  defp preview(branch, form, true) do
    with day when is_binary(day) <- form["day"],
         {:ok, day} <- Date.from_iso8601(day),
         <<time::binary-size(5)>> <- form["time"],
         {:ok, time} <- Time.from_iso8601(time <> ":00"),
         [base | _] <- Calendar.local_times(day, time, branch),
         {:ok, [_ | [_ | _] = repeats]} <-
           SeriesPlan.requests(branch, %{starts_at: base}, form) do
      dates =
        repeats
        |> Enum.take(4)
        |> Enum.map_join(" · ", fn request ->
          request.starts_at
          |> DateTime.shift_zone!(branch.time_zone)
          |> Elixir.Calendar.strftime("%d.%m %H:%M")
        end)

      count = length(repeats)
      {:ok, count, if(count > 4, do: dates <> " …", else: dates)}
    else
      _ -> :invalid
    end
  end
end
