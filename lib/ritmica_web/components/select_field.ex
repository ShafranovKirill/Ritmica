defmodule RitmicaWeb.SelectField do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:hide_label, :boolean, default: false)
  attr(:options, :list, default: [])
  attr(:staff, :list, default: [])
  attr(:value, :any, default: nil)
  attr(:required, :boolean, default: false)

  attr(:error, :string, default: nil)
  attr(:hint_id, :string, default: nil)
  attr(:journal_time, :boolean, default: false)

  slot :option do
    attr(:value, :any, required: true)
    attr(:label, :string, required: true)
    attr(:selected, :boolean)
  end

  def select(assigns) do
    items = assigns.options ++ Enum.map(assigns.option, &{&1.label, &1.value})
    selected = Enum.find(assigns.option, & &1[:selected])
    options = Enum.map(items, fn {label, value} -> {label, to_string(value)} end)
    choice = to_string(if selected, do: selected.value, else: assigns.value)

    {selected_label, selected_value} =
      Enum.find(options, fn {_, value} -> value == choice end) || List.first(options) || {"", ""}

    assigns =
      assign(assigns,
        options: options,
        selected_label: selected_label,
        value: selected_value,
        staff_by_value: Map.new(assigns.staff, &{to_string(&1.id), &1})
      )

    ~H"""
    <div class="work-field">
      <span id={@id <> "-label"} class={@hide_label && "work-sr-only"}>{@label}</span>
      <SaladUI.Select.select :let={builder} id={@id} name={@name} value={@value} default-value={@value}
        label={@selected_label} class="work-filter-select" phx-hook="FilterSelect"
        data-field-name={@name} data-journal-time={if @journal_time, do: "true"}
        data-required-message={@required && gettext("Заполните поле.")}>
        <SaladUI.Select.select_trigger builder={builder} class="work-filter-select-trigger"
          role="combobox" aria-invalid={@error && "true"} aria-describedby={Enum.join(Enum.reject([@error && @id <> "-error", @hint_id], &is_nil/1), " ")} aria-labelledby={@id <> "-label"} aria-expanded="false"
          aria-controls={@id <> "-content"} aria-required={to_string(@required)} />
        <SaladUI.Select.select_content builder={builder} class="work-filter-select-list" popover="manual"
          role="listbox" aria-labelledby={@id <> "-label"}>
          <div :for={{label, value} <- @options} class={@staff_by_value[value] && "work-filter-select-staff-option"}>
            <RitmicaWeb.StaffAvatar.avatar :for={person <- List.wrap(@staff_by_value[value])}
              name={person.name} photo={Map.get(person, :thumbnail_data)} />
            <SaladUI.Select.select_item builder={builder}
              label={label} value={value} class="work-filter-select-option" data-filter-select-option={label} data-value={value}
              aria-selected={to_string(value == @value)}>{label}</SaladUI.Select.select_item>
          </div>
        </SaladUI.Select.select_content>
      </SaladUI.Select.select>
      <RitmicaWeb.WorkplaceControls.field_error :if={@error} id={@id <> "-error"}>{@error}</RitmicaWeb.WorkplaceControls.field_error>
    </div>
    """
  end
end
