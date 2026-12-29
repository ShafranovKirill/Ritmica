defmodule RitmicaWeb.FilterBar do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]
  alias Phoenix.LiveView.JS

  attr(:class, :any, default: nil)
  attr(:compact, :boolean, default: false)
  attr(:rest, :global)
  slot(:inner_block, required: true)

  def form(assigns) do
    ~H"""
    <form class={["work-filter-bar", @class]} {@rest}>
      <.row compact={@compact}>{render_slot(@inner_block)}</.row>
    </form>
    """
  end

  attr(:class, :any, default: nil)
  attr(:compact, :boolean, default: false)
  slot(:inner_block, required: true)

  def row(assigns) do
    ~H"""
    <div class={["work-filter-row", @compact && "work-filter-row-compact", @class]}>{render_slot(@inner_block)}</div>
    """
  end

  attr(:id, :string, required: true)
  slot(:inner_block, required: true)

  def more(assigns) do
    ~H"""
    <div>
      <RitmicaWeb.WorkplaceControls.button id={@id} type="button" variant="icon" class="filter-toggle"
        aria-label={gettext("Дополнительно")} title={gettext("Дополнительно")}
        aria-controls={@id <> "-menu"} {%{popovertarget: @id <> "-menu"}}>
        <RitmicaWeb.WorkplaceControls.more_icon />
      </RitmicaWeb.WorkplaceControls.button>
      <SaladUI.Menu.menu id={@id <> "-menu"} popover="auto" role="group" aria-labelledby={@id}
        class="team-action-popover" phx-hook="TeamActionMenu">
        {render_slot(@inner_block)}
      </SaladUI.Menu.menu>
    </div>
    """
  end

  attr(:reset, :string, default: nil)
  attr(:class, :string, default: nil)
  slot(:inner_block, required: true)

  def empty(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.empty_state announce class={@class}>
      <span>{render_slot(@inner_block)}</span>
      <:action :if={@reset}>
        <RitmicaWeb.WorkplaceControls.action_link patch={@reset} variant="outline">{gettext("Сбросить")}</RitmicaWeb.WorkplaceControls.action_link>
      </:action>
    </RitmicaWeb.WorkplaceControls.empty_state>
    """
  end

  attr(:id, :string, required: true)
  attr(:count, :integer, default: 0)
  attr(:reset, :string, default: nil)
  attr(:live, :boolean, default: false)
  slot(:inner_block, required: true)

  def panel(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.button id={@id <> "-toggle"} type="button"
      variant="outline" class="filter-toggle" title={gettext("Фильтры")}
      aria-label={gettext("Фильтры")} aria-controls={@id} aria-haspopup="dialog" {%{popovertarget: @id}}>
      <svg width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
        <use href="#ritmica-icon-settings-2" />
      </svg>
      <span :if={@count > 0} class="filter-count">{@count}</span>
    </RitmicaWeb.WorkplaceControls.button>
    <section id={@id} popover="auto" role="dialog" aria-label={gettext("Фильтры")}
      class="work-card list-filter-panel" phx-hook="ListFilters">
      <header>
        <strong>{gettext("Фильтры")}</strong>
        <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" class="table-action"
          aria-label={gettext("Закрыть")} {%{popovertarget: @id, popovertargetaction: "hide"}}>
          <svg width="16" height="16" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><use href="#ritmica-icon-x" /></svg>
        </RitmicaWeb.WorkplaceControls.button>
      </header>
      <div class="list-filter-fields">{render_slot(@inner_block)}</div>
      <footer :if={!@live || @reset}>
        <RitmicaWeb.WorkplaceControls.action_link :if={@reset} patch={@reset} variant="outline">{gettext("Сбросить")}</RitmicaWeb.WorkplaceControls.action_link>
        <RitmicaWeb.WorkplaceControls.button :if={!@live} type="submit" variant="primary">{gettext("Применить")}</RitmicaWeb.WorkplaceControls.button>
      </footer>
    </section>
    """
  end

  def count(params, keys), do: Enum.count(keys, &(params[&1] not in [nil, ""]))

  attr(:id, :string, required: true)
  attr(:value, :any, default: nil)
  attr(:options, :list, required: true)

  def sort(assigns) do
    selected =
      if Enum.any?(assigns.options, fn {_, key} -> key == assigns.value end),
        do: assigns.value,
        else: ""

    assigns = assign(assigns, :value, selected)

    ~H"""
    <div class="list-sort" data-active={to_string(@value not in [nil, ""])}>
      <.select id={@id} name="sort" label={gettext("Сортировка")} value={@value} options={@options} />
      <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor"
        stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <path d="M7 20V4m-4 4 4-4 4 4m6-4v16m-4-4 4 4 4-4" />
      </svg>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:value, :string, default: nil)

  def customer_sort(assigns) do
    ~H"""
    <.sort id={@id} value={@value}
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
    all = if assigns.include_all, do: [{gettext("Все локации"), assigns.all_value}], else: []

    assigns = assign(assigns, :options, all ++ options(assigns.branches) ++ assigns.extra_options)

    ~H"""
    <.select id={"filter-#{String.replace(@name, ~r/[^A-Za-z0-9_-]+/, "-")}"} name={@name}
      label={gettext("Локация")} options={@options} value={@value || @all_value} required={@required} />
    """
  end

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:options, :list, required: true)
  attr(:staff, :list, default: [])
  attr(:value, :any, default: nil)
  attr(:required, :boolean, default: false)

  attr(:error, :string, default: nil)

  def select(assigns) do
    ~H"""
    <RitmicaWeb.SelectField.select id={@id} name={@name} label={@label} options={@options} staff={@staff} value={@value} required={@required} error={@error} />
    """
  end

  attr(:id, :string, required: true)
  attr(:from, :any, default: nil)
  attr(:to, :any, default: nil)
  attr(:from_name, :string, default: "starts_on")
  attr(:to_name, :string, default: "ends_on")
  attr(:errors, :map, default: %{})
  attr(:required, :boolean, default: false)
  attr(:show_label, :boolean, default: false)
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
      data-empty-label={gettext("Весь период")} data-show-label={@show_label && "true"}>
      <label id={@id <> "-label"} for={@id <> "-trigger"}>{gettext("Период")}</label>
      <SaladUI.Popover.popover_trigger target={@panel_id}>
        <SaladUI.Button.button id={@id <> "-trigger"} type="button" class="work-filter-period-trigger" variant="outline"
          data-period-trigger aria-labelledby={@id <> "-label " <> @id <> "-value"} aria-expanded="false" aria-controls={@panel_id}>
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
            <use href="#ritmica-icon-calendar-days" />
          </svg>
          <span id={@id <> "-value"} data-period-value>{period_value(@from, @to, @presets)}</span>
          <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
            <use href="#ritmica-icon-chevron-down" />
          </svg>
        </SaladUI.Button.button>
      </SaladUI.Popover.popover_trigger>
      <SaladUI.Popover.popover_content id={@panel_id} side="bottom" align="start"
        class="work-filter-period-panel" data-period-panel
        data-period-open={JS.set_attribute({"data-state", "open"})}
        data-period-close={JS.set_attribute({"data-state", "closed"})}>
        <SaladUI.Button.button :for={{label, from, to} <- @presets} type="button" variant="outline" class="work-filter-period-option"
          data-period-from={from} data-period-to={to} aria-pressed={to_string(@from == from and @to == to)}>
          {label}
        </SaladUI.Button.button>
        <div>
          <SaladUI.Button.button type="button" variant="outline" class="work-filter-period-option"
            data-period-custom-toggle aria-expanded="false" aria-controls={@id <> "-custom"}>
            {gettext("За период")}
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true">
              <use href="#ritmica-icon-chevron-down" />
            </svg>
          </SaladUI.Button.button>
          <div id={@id <> "-custom"} class="work-filter-period-dates" data-period-custom hidden
            phx-mounted={JS.ignore_attributes("hidden")}>
            <.field name={@from_name} type="date" label={if @utc, do: gettext("С даты (UTC)"), else: gettext("С даты")}
              value={@from} error={@errors[@from_name]} required={@required} />
            <.field name={@to_name} type="date" label={if @utc, do: gettext("По дату (UTC)"), else: gettext("По дату")}
              value={@to} error={@errors[@to_name]} required={@required} />
            <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" class="work-filter-period-done" data-period-done>
              {gettext("Готово")}
            </RitmicaWeb.WorkplaceControls.button>
          </div>
        </div>
        <SaladUI.Button.button :if={!@required} type="button" variant="outline" class="work-filter-period-option"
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
      nil -> range_label(RitmicaWeb.Values.date_label(from), RitmicaWeb.Values.date_label(to))
    end
  end

  defp range_label(nil, nil), do: gettext("Весь период")
  defp range_label(day, day), do: day
  defp range_label(first, last), do: "#{first || "…"} – #{last || "…"}"
end
