defmodule RitmicaWeb.SpaceField do
  use Phoenix.Component
  alias Ritmica.Spaces.Availability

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
    spaces = Availability.compatible(assigns.spaces, assigns.service_id)
    selected = Enum.find(spaces, &(to_string(&1.id) == to_string(assigns.value)))
    stale = !selected and assigns.value not in [nil, ""]
    selected = selected || if(!stale and length(spaces) == 1, do: hd(spaces))

    error =
      assigns.error ||
        cond do
          spaces == [] -> "Нет подходящих пространств для этой услуги"
          stale -> "Выбранное пространство недоступно для этой услуги"
          selected -> preview(assigns, selected.id)
          true -> nil
        end

    assigns = assign(assigns, choices: spaces, selected: selected, error: error)

    ~H"""
    <div :if={length(@choices) <= 1 && (@selected || @choices == [])} class="work-field">
      <span>Пространство</span>
      <input type="hidden" name={@name} id={@id} value={@selected && @selected.id} />
      <.label :if={@selected} space={@selected} />
      <RitmicaWeb.WorkplaceControls.field_error :if={@error} id={@id <> "-error"}>{@error}</RitmicaWeb.WorkplaceControls.field_error>
    </div>
    <RitmicaWeb.AdminFields.field :if={length(@choices)>1 || (!@selected && @choices != [])}
      type="select" id={@id} name={@name} label="Пространство" required
      options={[{"Выберите пространство",""} | RitmicaWeb.AdminFields.options(@choices)]}
      value={@selected && @selected.id} error={@error} />
    """
  end

  attr(:space, :any, required: true)

  def label(assigns) do
    ~H"""
    <span><span :if={@space} aria-hidden="true" style={"color: #{@space.color}"}>● </span>{if @space, do: @space.name, else: "Не указано"}</span>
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
    case Ritmica.OrganizationStorage.run(org, fn ->
           Availability.check(org, [Map.put(row, :space_id, id)],
             exclude_sessions: a.exclude_sessions,
             exclude_reservations: a.exclude_reservations,
             exclude_bookings: a.exclude_bookings
           )
         end) do
      {:error, {:space, message}} -> message
      _ -> nil
    end
  end

  defp preview(_, _), do: nil
end
