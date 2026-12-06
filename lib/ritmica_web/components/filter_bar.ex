defmodule RitmicaWeb.FilterBar do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]
  alias Phoenix.LiveView.JS

  attr(:class, :any, default: nil)
  attr(:rest, :global)
  slot(:inner_block, required: true)

  def form(assigns) do
    ~H"""
    <form class={["work-filter-bar", @class]} {@rest}>
      <div class="work-filter-row">{render_slot(@inner_block)}</div>
    </form>
    """
  end

  attr(:id, :string, required: true)
  attr(:value, :string, default: nil)

  def customer_sort(assigns) do
    ~H"""
    <.select id={@id} name="sort" label={gettext("Сортировка")} value={@value}
      options={[{gettext("Сначала ранние"), ""}, {gettext("Сначала новые"), "newest"}, {gettext("По имени клиента"), "name"}]} />
    """
  end

  def customer_order(value), do: Map.get(%{"newest" => :newest, "name" => :name}, value, :id)

  attr(:name, :string, default: "branch")
  attr(:branches, :list, required: true)
  attr(:value, :any, default: nil)
  attr(:include_all, :boolean, default: true)
  attr(:all_value, :string, default: "")
  attr(:extra_options, :list, default: [])
  attr(:required, :boolean, default: false)

  def branch(assigns) do
    all = if assigns.include_all, do: [{gettext("Все филиалы"), assigns.all_value}], else: []

    assigns = assign(assigns, :options, all ++ options(assigns.branches) ++ assigns.extra_options)

    ~H"""
    <.select id={"filter-#{String.replace(@name, ~r/[^A-Za-z0-9_-]+/, "-")}"} name={@name}
      label={gettext("Филиал")} options={@options} value={@value || @all_value} required={@required} />
    """
  end

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:options, :list, required: true)
  attr(:value, :any, default: nil)
  attr(:required, :boolean, default: false)

  def select(assigns) do
    options = Enum.map(assigns.options, fn {label, value} -> {label, to_string(value)} end)
    choice = to_string(assigns.value)

    {selected_label, selected_value} =
      Enum.find(options, fn {_, value} -> value == choice end) || List.first(options) || {"", ""}

    assigns =
      assign(assigns, options: options, selected_label: selected_label, value: selected_value)

    ~H"""
    <div class="work-field">
      <span id={@id <> "-label"}>{@label}</span>
      <SaladUI.Select.select :let={builder} id={@id} name={@name} value={@value} default-value={@value}
        label={@selected_label} class="work-filter-select" phx-hook="FilterSelect"
        data-required-message={@required && gettext("Заполните поле.")}>
        <SaladUI.Select.select_trigger builder={builder} class="work-filter-select-trigger"
          role="combobox" aria-labelledby={@id <> "-label"} aria-expanded="false"
          aria-controls={@id <> "-content"} aria-required={to_string(@required)} />
        <SaladUI.Select.select_content builder={builder} class="work-filter-select-list"
          role="listbox" aria-labelledby={@id <> "-label"}>
          <SaladUI.Select.select_item :for={{label, value} <- @options} builder={builder}
            label={label} value={value} class="work-filter-select-option" data-filter-select-option={label}
            aria-selected={to_string(value == @value)}>
            {label}
          </SaladUI.Select.select_item>
        </SaladUI.Select.select_content>
      </SaladUI.Select.select>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:from, :any, default: nil)
  attr(:to, :any, default: nil)
  attr(:from_name, :string, default: "starts_on")
  attr(:to_name, :string, default: "ends_on")
  attr(:errors, :map, default: %{})
  attr(:required, :boolean, default: false)
  attr(:utc, :boolean, default: false)
  attr(:time_zone, :string, default: "Etc/UTC")

  def period(assigns) do
    today = assigns.time_zone |> DateTime.now!() |> DateTime.to_date()
    yesterday = Date.add(today, -1)

    presets = [
      {gettext("Сегодня"), today, today},
      {gettext("Вчера"), yesterday, yesterday},
      {gettext("Неделя"), Date.beginning_of_week(today), Date.end_of_week(today)},
      {gettext("Месяц"), Date.beginning_of_month(today), Date.end_of_month(today)}
    ]

    presets =
      Enum.map(presets, fn {label, from, to} -> {label, to_string(from), to_string(to)} end)

    assigns =
      assign(assigns,
        presets: presets,
        from: to_string(assigns.from),
        to: to_string(assigns.to),
        panel_id: assigns.id <> "-panel"
      )

    ~H"""
    <SaladUI.Popover.popover id={@id} class="work-field work-filter-period" phx-hook="FilterPeriod"
      data-empty-label={gettext("Весь период")}>
      <label id={@id <> "-label"} for={@id <> "-trigger"}>{gettext("Период")}</label>
      <SaladUI.Popover.popover_trigger target={@panel_id}>
        <SaladUI.Button.button id={@id <> "-trigger"} type="button" class="work-filter-period-trigger" variant="ghost"
          data-period-trigger aria-labelledby={@id <> "-label " <> @id <> "-value"} aria-expanded="false" aria-controls={@panel_id}>
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
            <use href="/work-assets/vendor/lucide.svg#calendar-days" />
          </svg>
          <span id={@id <> "-value"} data-period-value>{period_value(@from, @to, @presets)}</span>
          <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
            <use href="/work-assets/vendor/lucide.svg#chevron-down" />
          </svg>
        </SaladUI.Button.button>
      </SaladUI.Popover.popover_trigger>
      <SaladUI.Popover.popover_content id={@panel_id} side="bottom" align="start"
        class="work-filter-period-panel" data-period-panel
        data-period-open={JS.set_attribute({"data-state", "open"})}
        data-period-close={JS.set_attribute({"data-state", "closed"})}>
        <SaladUI.Button.button :for={{label, from, to} <- @presets} type="button" variant="ghost" class="work-filter-period-option"
          data-period-from={from} data-period-to={to} aria-pressed={to_string(@from == from and @to == to)}>
          {label}
        </SaladUI.Button.button>
        <div>
          <SaladUI.Button.button type="button" variant="ghost" class="work-filter-period-option"
            data-period-custom-toggle aria-expanded="false" aria-controls={@id <> "-custom"}>
            {gettext("За период")}
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
              <use href="/work-assets/vendor/lucide.svg#chevron-down" />
            </svg>
          </SaladUI.Button.button>
          <div id={@id <> "-custom"} class="work-filter-period-dates" data-period-custom hidden
            phx-mounted={JS.ignore_attributes("hidden")}>
            <.field name={@from_name} type="date" label={if @utc, do: gettext("С даты (UTC)"), else: gettext("С даты")}
              value={@from} error={@errors[@from_name]} required={@required} />
            <.field name={@to_name} type="date" label={if @utc, do: gettext("По дату (UTC)"), else: gettext("По дату")}
              value={@to} error={@errors[@to_name]} required={@required} />
            <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline work-filter-period-done" data-period-done>
              {gettext("Готово")}
            </SaladUI.Button.button>
          </div>
        </div>
        <SaladUI.Button.button :if={!@required} type="button" variant="ghost" class="work-filter-period-option"
          data-period-from="" data-period-to="" aria-pressed={to_string(@from == "" and @to == "")}>
          {gettext("Весь период")}
        </SaladUI.Button.button>
      </SaladUI.Popover.popover_content>
    </SaladUI.Popover.popover>
    """
  end

  defp period_value(from, to, presets) do
    case Enum.find(presets, fn {_, first, last} -> first == from and last == to end) do
      {label, _, _} -> label
      nil -> range_label(date_label(from), date_label(to))
    end
  end

  defp range_label(nil, nil), do: gettext("Весь период")
  defp range_label(day, day), do: day
  defp range_label(first, last), do: "#{first || "…"} – #{last || "…"}"

  defp date_label(value) do
    case Date.from_iso8601(value) do
      {:ok, day} -> Calendar.strftime(day, "%d.%m.%Y")
      _ -> nil
    end
  end
end
