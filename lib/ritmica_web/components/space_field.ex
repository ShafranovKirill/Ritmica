defmodule RitmicaWeb.SpaceField do
  use Phoenix.Component
  alias Ritmica.Spaces.Selection

  def selected_id(spaces, service, value) do
    space = preferred(Selection.compatible(spaces, service), value)
    space && space.id
  end

  def form_value(spaces, service, value), do: to_string(selected_id(spaces, service, value))

  # Keep a compatible choice before falling back to the location's display order.
  defp preferred(choices, value) do
    Enum.find(choices, List.first(choices), &(to_string(&1.id) == to_string(value)))
  end

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:spaces, :list, required: true)
  attr(:value, :any, default: nil)
  attr(:service_id, :any, default: nil)
  attr(:row, :any, default: nil)
  attr(:org_id, :integer, default: nil)
  attr(:exclude_reservations, :list, default: [])
  attr(:exclude_sessions, :list, default: [])
  attr(:exclude_bookings, :list, default: [])
  attr(:error, :string, default: nil)

  def field(assigns) do
    spaces = Selection.compatible(assigns.spaces, assigns.service_id)
    selected = preferred(spaces, assigns.value)

    error =
      assigns.error ||
        cond do
          selected -> preview(assigns, selected.id)
          assigns.spaces != [] -> "Нет подходящих пространств для этой услуги"
          true -> nil
        end

    assigns = assign(assigns, choices: spaces, selected: selected, error: error)

    ~H"""
    <%= if length(@choices) > 1 do %>
      <RitmicaWeb.AdminFields.field type="select" id={@id} name={@name}
        label="Пространство" required options={RitmicaWeb.AdminFields.options(@choices)}
        value={@selected.id} error={@error} />
    <% else %>
      <input :if={@selected} type="hidden" name={@name} id={@id} value={@selected.id} />
      <RitmicaWeb.WorkplaceControls.field_error :if={@error} id={@id <> "-error"}>{@error}</RitmicaWeb.WorkplaceControls.field_error>
    <% end %>
    """
  end

  attr(:space, :any, required: true)

  def label(assigns) do
    ~H"""
    <span :if={@space}><span aria-hidden="true" style={"color: #{@space.color}"}>● </span>{@space.name}</span>
    """
  end

  attr(:dates, :any, default: nil)

  def conflicts(assigns) do
    ~H"""
    <div :if={@dates} class="admin-actions">
      <.link :for={item <- @dates} href={RitmicaWeb.JournalPaths.journal_path(item.org,item.branch,%{"day" => Date.to_iso8601(item.day)})} target="_blank" rel="noopener" class="table-entity-link">Журнал · {Calendar.strftime(item.day,"%d.%m.%Y")}</.link>
    </div>
    """
  end

  defp preview(
         %{
           org_id: org,
           row: %{starts_at: %DateTime{}, ends_at: %DateTime{}, branch_id: _, service_id: _} = row
         } = a,
         id
       )
       when is_integer(org) do
    case Ritmica.Spaces.check_availability(org, [Map.put(row, :space_id, id)],
           exclude_sessions: a.exclude_sessions,
           exclude_reservations: a.exclude_reservations,
           exclude_bookings: a.exclude_bookings
         ) do
      {:error, {:space, message}} -> message
      _ -> nil
    end
  end

  defp preview(_, _), do: nil
end
