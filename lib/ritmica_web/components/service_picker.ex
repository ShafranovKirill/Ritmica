defmodule RitmicaWeb.ServicePicker do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:value, :any, required: true)
  attr(:query_name, :string, required: true)
  attr(:query, :string, default: nil)
  attr(:categories, :list, required: true)
  attr(:items, :list, required: true)
  attr(:error, :string, default: nil)
  attr(:shortcuts, :list, default: [])

  def picker(assigns) do
    query = String.downcase(String.trim(assigns.query || ""))
    groups = groups(assigns.items, assigns.categories, query)

    shortcuts = Enum.filter(assigns.shortcuts, &matches?(&1.name, query))
    visible = shortcuts ++ Enum.flat_map(groups, &elem(&1, 1))

    hidden_choice =
      Enum.any?(
        assigns.shortcuts ++ assigns.items,
        &(to_string(&1.id) == to_string(assigns.value))
      ) &&
        !Enum.any?(visible, &(to_string(&1.id) == to_string(assigns.value)))

    assigns =
      assign(assigns,
        groups: groups,
        visible_shortcuts: shortcuts,
        hidden_choice: hidden_choice
      )

    ~H"""
    <div id={@id} class="service-picker" role="group" aria-label={gettext("Услуги")}>
      <RitmicaWeb.AdminFields.field type="search" id={@id <> "-search"} name={@query_name} error={@error} label={gettext("Поиск по услугам")} value={@query} phx-debounce="150" />
      <input :if={@hidden_choice} type="hidden" name={@name} value={@value}/>
      <.option :for={item <- @visible_shortcuts} item={item} name={@name} value={@value}/>
      <RitmicaWeb.Disclosure.section :for={{category, rows} <- @groups} id={"#{@id}-category-#{category.id || "other"}"} open data-search-query={@query} class="appointment-service-group">
        <:title>{category.name}</:title>
        <.option :for={item <- rows} item={item} name={@name} value={@value}/>
      </RitmicaWeb.Disclosure.section>
      <p :if={@groups == [] && @visible_shortcuts == []} class="ritmica-empty-inline work-hint" role="status">{gettext("Услуги не найдены")}</p>
    </div>
    """
  end

  defp matches?(name, query), do: String.contains?(String.downcase(name), query)

  defp option(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.radio class="booking-option" name={@name} value={@item.id} checked={to_string(@value) == to_string(@item.id)}>
      <span><strong>{@item.name}</strong><small :if={@item[:duration]}>{@item.duration}</small></span>
      <span :if={@item[:price]} class="booking-price">{@item.price}</span>
    </RitmicaWeb.WorkplaceControls.radio>
    """
  end

  defp groups(items, categories, query) do
    items = Enum.group_by(items, & &1.category_id)

    for category <- categories ++ [%{id: nil, name: gettext("Услуги")}],
        rows = Map.get(items, category.id, []),
        matches =
          if(matches?(category.name, query),
            do: rows,
            else: Enum.filter(rows, &matches?(&1.name, query))
          ),
        matches != [],
        do: {category, matches}
  end

  def multiple(assigns) do
    query = String.downcase(String.trim(assigns.row["query"] || ""))
    groups = groups(assigns.items, assigns.categories, query)
    visible = for {_, items} <- groups, item <- items, do: to_string(item.id)
    assigns = assign(assigns, groups: groups, hidden: assigns.row["service_ids"] -- visible)

    ~H"""
    <div hidden={@row["service_mode"] != "selected"} class="service-picker admin-stack">
      <RitmicaWeb.AdminFields.field type="search" name={@prefix <> "[query]"} label={gettext("Поиск по услугам и категориям")} value={@row["query"]}/>
      <div class="admin-actions">
        <span>{gettext("Выбрано услуг: %{count}", count: length(@row["service_ids"]))}</span>
        <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-target={@target} phx-value-key={@key} phx-click="clear">{gettext("Очистить")}</RitmicaWeb.WorkplaceControls.button>
      </div>
      <input :for={id <- @hidden} type="hidden" name={@prefix <> "[service_ids][]"} value={id}/>
      <RitmicaWeb.Disclosure.section :for={{category,rows} <- @groups} id={"space-#{@key}-category-#{category.id}"} open class="appointment-service-group">
        <:title>{category.name}</:title>
        <SaladUI.Label.label class="service-toggle">
          <RitmicaWeb.WorkplaceControls.checkbox name={"category_toggle[#{@key}][#{category.id}]"} checked={Enum.all?(Enum.filter(@items,&(&1.category_id == category.id)),&(to_string(&1.id) in @row["service_ids"]))}
            phx-change="category" phx-target={@target}/>
          {gettext("Вся категория")}
        </SaladUI.Label.label>
        <SaladUI.Label.label :for={item <- rows} class="booking-option">
          <RitmicaWeb.WorkplaceControls.checkbox name={@prefix <> "[service_ids][]"} value={item.id} checked={to_string(item.id) in @row["service_ids"]}/>
          {item.name}
        </SaladUI.Label.label>
      </RitmicaWeb.Disclosure.section>
      <p :if={@groups == []} class="ritmica-empty-inline work-hint">{gettext("Услуги не найдены")}</p>
    </div>
    """
  end
end
