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
    items = Enum.group_by(assigns.items, & &1.category_id)

    groups =
      for category <- assigns.categories ++ [%{id: nil, name: gettext("Услуги")}],
          rows = Map.get(items, category.id, []),
          matches =
            if(matches?(category.name, query),
              do: rows,
              else: Enum.filter(rows, &matches?(&1.name, query))
            ),
          matches != [],
          do: {category, matches}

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
      <RitmicaWeb.AdminFields.field id={@id <> "-search"} name={@query_name} error={@error} label={gettext("Поиск по услугам")} value={@query} phx-debounce="150" />
      <input :if={@hidden_choice} type="hidden" name={@name} value={@value}/>
      <.option :for={item <- @visible_shortcuts} item={item} name={@name} value={@value}/>
      <RitmicaWeb.Disclosure.section :for={{category, rows} <- @groups} id={"#{@id}-category-#{category.id || "other"}"} open data-search-query={@query} class="appointment-service-group">
        <:title>{category.name}</:title>
        <.option :for={item <- rows} item={item} name={@name} value={@value}/>
      </RitmicaWeb.Disclosure.section>
      <p :if={@groups == [] && @visible_shortcuts == []} class="work-hint" role="status">{gettext("Услуги не найдены")}</p>
    </div>
    """
  end

  defp matches?(name, query), do: String.contains?(String.downcase(name), query)

  defp option(assigns) do
    ~H"""
    <SaladUI.Label.label class="booking-option">
      <RitmicaWeb.WorkplaceControls.input type="radio" name={@name} value={@item.id} checked={to_string(@value) == to_string(@item.id)} />
      <span><strong>{@item.name}</strong><small :if={@item[:duration]}>{@item.duration}</small></span>
      <span :if={@item[:price]} class="booking-price">{@item.price}</span>
    </SaladUI.Label.label>
    """
  end
end
