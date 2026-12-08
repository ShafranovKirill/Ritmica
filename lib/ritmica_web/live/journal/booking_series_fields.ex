defmodule RitmicaWeb.BookingSeriesFields do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.AdminFields

  attr(:form, :map, required: true)
  attr(:shared_settings?, :boolean, default: true)
  attr(:templates, :list, default: [])
  attr(:target, :any, required: true)

  def panel(assigns) do
    enabled = assigns.form["series_enabled"] in ["true", "on", true]
    frequency = assigns.form["series_frequency"] || "day"

    assigns =
      assign(assigns,
        enabled: enabled,
        frequency: frequency,
        gap_label:
          %{
            "day" => gettext("Пропускать дней"),
            "week" => gettext("Пропускать недель"),
            "month" => gettext("Пропускать месяцев")
          }[frequency],
        template_options: [
          {gettext("Новый шаблон"), "new"} | Enum.map(assigns.templates, &{&1.name, &1.id})
        ]
      )

    ~H"""
    <div class="admin-stack">
      <SaladUI.Label.label class="work-field">
        <RitmicaWeb.WorkplaceControls.checkbox name="entry[series_enabled]" value="true" checked={@enabled} />
        {gettext("Повторять запись")}
      </SaladUI.Label.label>
      <AdminFields.field type="select" name="entry[series_template]" label={gettext("Повторять по шаблону")}
        value={@form["series_template"] || "new"} options={@template_options} />
      <SaladUI.Label.label :if={@shared_settings?} class="work-field">
        <span>{gettext("Название шаблона")}</span>
        <SaladUI.Input.input name="entry[series_name]" placeholder={gettext("Введите название шаблона")} maxlength="100" value={@form["series_name"]} />
      </SaladUI.Label.label>
      <AdminFields.field type="select" name="entry[series_frequency]" label={gettext("Повторение")} value={@frequency}
        options={[{gettext("Ежедневно"), "day"}, {gettext("Еженедельно"), "week"}, {gettext("Ежемесячно"), "month"}]} />
      <AdminFields.field type="number" name="entry[series_gap]" label={@gap_label}
        min="0" max="364" value={@form["series_gap"] || "0"} />
      <SaladUI.Button.button :if={@shared_settings?} type="button" class="work-button work-outline" phx-click="save-series-template" phx-target={@target}>
        {gettext("Сохранить шаблон")}
      </SaladUI.Button.button>
      <AdminFields.field type="time" name="entry[series_time]" label={gettext("Время")} value={@form["series_time"] || @form["time"]} />
      <AdminFields.field type="date" name="entry[series_day]" label={gettext("Дата начала")} value={@form["series_day"] || @form["day"]} />
      <AdminFields.field type="select" name="entry[series_end]" label={gettext("Окончание")} value={@form["series_end"] || "count"}
        options={[{gettext("Макс. повторов"), "count"}, {gettext("Выбрать дату"), "date"}]} />
      <AdminFields.field :if={@form["series_end"] != "date"} type="number" name="entry[series_count]" label={gettext("Количество повторов")}
        min="1" max="103" value={@form["series_count"] || "1"} />
      <AdminFields.field :if={@form["series_end"] == "date"} type="date" name="entry[series_until]" label={gettext("Дата окончания")}
        min={@form["series_day"] || @form["day"]} value={@form["series_until"]} />
      <AdminFields.field type="select" name="entry[series_client]" label={gettext("Повторять записи")}
        options={[{gettext("С выбранным клиентом"), "same"}, {gettext("Без клиента"), "none"}]} value={@form["series_client"] || "same"} />
    </div>
    """
  end
end
