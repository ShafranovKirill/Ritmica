defmodule RitmicaWeb.History do
  @moduledoc "Ordered, already authorized event pages. Group adjacent dates without sorting the ledger."
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.{Values, OperationsLive.AuditCatalog}

  attr(:id, :string, required: true)
  attr(:rows, :list, required: true)
  attr(:zone, :string, required: true)
  attr(:title, :any, required: true)
  attr(:authors, :map, default: %{})
  attr(:empty, :string, default: nil)
  slot(:detail)
  slot(:continuation)

  def events(assigns) do
    groups = Enum.chunk_by(assigns.rows, &Values.local(at(&1), assigns.zone, "%Y-%m-%d"))
    assigns = assign(assigns, :groups, groups)

    ~H"""
    <p :if={@rows == [] && @empty} class="work-hint">{@empty}</p>
    <section :for={group <- @groups} class="history-day">
      <h4 class="work-hint">{Values.local(at(hd(group)),@zone,"%d.%m.%Y")}</h4>
      <ol class="work-history">
        <li :for={row <- group} id={"#{@id}-#{key(row)}"} data-subject={Map.get(row,:subject)}>
          <div class="history-meta">
            <time datetime={DateTime.to_iso8601(at(row))}>{Values.local(at(row),@zone,"%H:%M")}</time>
            <span class="work-hint">{author(row,@authors)}</span>
          </div>
          <strong>{@title.(row)}</strong>
          {render_slot(@detail,row)}
        </li>
      </ol>
    </section>
    {render_slot(@continuation)}
    """
  end

  defp key(%{source: source, id: id}), do: "#{source}-#{id}"
  defp key(row), do: row.id
  defp at(%{date: date}), do: date
  defp at(row), do: row.inserted_at
  defp author(%{initiator: _} = row, _), do: AuditCatalog.author(row)

  defp author(%{audit_initiator: source} = row, _) when is_binary(source),
    do: AuditCatalog.author(%{actor: row.actor_name, initiator: source})

  defp author(%{initiative: kind}, _) when kind in [:guest, :customer],
    do: AuditCatalog.initiator(to_string(kind))

  defp author(%{actor_id: nil}, _), do: gettext("Система")

  defp author(row, names),
    do:
      Map.get(row, :actor_name) || names[row.actor_id] ||
        gettext("Сотрудник №%{event_actor_id}", event_actor_id: row.actor_id)

  attr(:event, :map, required: true)
  attr(:zone, :string, required: true)

  def snapshot(assigns) do
    data = (assigns.event.change || %{})["snapshot"] || %{}
    assigns = assign(assigns, data: data, change: assigns.event.change || %{})

    ~H"""
    <span :if={@data["starts_at"]}>
      <span :if={@change["previous_start"]}>{stamp(@change["previous_start"],@zone)} → </span>{stamp(@data["starts_at"],@zone)}
    </span>
    <span :if={@data["performer_name"]}>
      <span :if={@change["previous_performer"]}>{@change["previous_performer"]} → </span>{@data["performer_name"]}
    </span>
    <span :if={is_integer(@data["duration_minutes"])}>{Values.duration(@data["duration_minutes"])}</span>
    <span :if={status = attendance(@data["attendance"] || if(@event.kind == :attendance_changed, do: @change["current"]))}>
      <span :if={@event.kind == :attendance_changed && attendance(@change["previous"])}>{attendance(@change["previous"])} → </span>{status}
    </span>
    """
  end

  defp stamp(iso, zone) do
    case DateTime.from_iso8601(iso) do
      {:ok, date, _} -> Values.local(date, zone)
      _ -> "—"
    end
  end

  defp attendance("cancelled"), do: gettext("Запись отменена")
  defp attendance("waiting"), do: gettext("Ожидание")
  defp attendance("arrived"), do: gettext("Пришёл")
  defp attendance("no_show"), do: gettext("Не пришёл")
  defp attendance("acknowledged"), do: gettext("Подтвердил")
  defp attendance(_), do: nil
end
