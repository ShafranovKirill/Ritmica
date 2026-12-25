defmodule RitmicaWeb.WeeklyHours do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.Organizations.LocationDetails
  alias RitmicaWeb.{AdminFields, WorkplaceControls}

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:values, :map, required: true)
  attr(:error, :string, default: nil)
  attr(:errors, :map, default: %{})
  attr(:grouped, :boolean, default: false)

  def rows(assigns) do
    days = [
      gettext("Понедельник"),
      gettext("Вторник"),
      gettext("Среда"),
      gettext("Четверг"),
      gettext("Пятница"),
      gettext("Суббота"),
      gettext("Воскресенье")
    ]

    days = Enum.with_index(days, 1)

    groups =
      if assigns.grouped do
        {weekdays, weekend} = Enum.split(days, 5)
        [{gettext("Будни"), weekdays}, {gettext("Суббота и воскресенье"), weekend}]
      else
        [{nil, days}]
      end

    assigns = assign(assigns, :groups, groups)

    ~H"""
    <div id={@id}>
      <div :for={{title, days} <- @groups} class={title && "branch-hours-group"} role={title && "group"} aria-label={title}>
        <h4 :if={title}>{title}</h4>
        <.row :for={{label, index} <- days} id={@id} name={@name} values={@values}
          error={@error} errors={@errors} label={label} index={index} />
      </div>
    </div>
    """
  end

  defp row(assigns) do
    ~H"""
    <div class="branch-hours-row">
      <% day = to_string(@index) %>
      <% row = @values[day] || %{} %>
      <% prefix = @name <> "[#{day}]" %>
      <% id = @id <> "-#{day}" %>
      <% enabled = row["enabled"] in [true, "true"] %>
      <% error = @errors[day] || if(enabled && !LocationDetails.valid_interval?(row["from"], row["to"]), do: @error) %>
      <SaladUI.Label.label class="service-toggle branch-day-toggle">
        <WorkplaceControls.checkbox id={id <> "-enabled"} role="switch" value="true" name={prefix <> "[enabled]"} checked={enabled} />
        <span>{@label}</span>
      </SaladUI.Label.label>
      <div class="branch-hours-times" hidden={!enabled}>
        <AdminFields.field type="time" id={id <> "-from"} name={prefix <> "[from]"} label={gettext("Открытие")}
          aria-label={gettext("%{day}, открытие", day: @label)} value={row["from"]} />
        <AdminFields.field type="time" id={id <> "-to"} name={prefix <> "[to]"} label={gettext("Закрытие")}
          aria-label={gettext("%{day}, закрытие", day: @label)} value={row["to"]} error={error} />
      </div>
      <span :if={!enabled} class="work-hint">{gettext("Выходной")}</span>
    </div>
    """
  end
end
