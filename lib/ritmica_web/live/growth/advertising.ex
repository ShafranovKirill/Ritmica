defmodule RitmicaWeb.GrowthLive.Advertising do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.GrowthLive.Fields, only: [message: 1]
  alias Ritmica.Analytics
  alias RitmicaWeb.GrowthLive

  def load(section, actor, org, branch, params) do
    with {:ok, data} <- selection(actor, org, branch, params) do
      {:ok, if(section == :sources, do: sources(actor, org.id, data), else: data)}
    end
  end

  def selection(actor, org, branch, params) do
    with {:ok, connections} <- Analytics.connections(actor, org.id) do
      active = Enum.find(connections, & &1.active)

      selected =
        case params["connection"] do
          nil -> active || List.first(connections)
          raw -> Enum.find(connections, &(&1.id == id(raw)))
        end

      zone = (selected && selected.time_zone) || (branch && branch.time_zone) || "Europe/Moscow"
      today = DateTime.now!(zone) |> DateTime.to_date()
      start = params["from"] || Date.to_iso8601(Date.add(today, -29))
      stop = params["to"] || Date.to_iso8601(today)

      data = %{
        connections: connections,
        active: active,
        selected: selected,
        from: start,
        to: stop,
        zone: zone,
        report: nil,
        report_error: if(params["connection"] && !selected, do: message(:not_found))
      }

      {:ok, data}
    end
  end

  defp sources(actor, org, %{selected: connection} = data) when not is_nil(connection) do
    with {:ok, first, last} <- dates(data.from, data.to),
         {:ok, report} <- Analytics.report(actor, org, connection.id, first, last),
         {:ok, activity} <- Analytics.activity(actor, org, connection.id) do
      Map.merge(data, %{report: report, imports: activity.imports})
    else
      {:error, reason} -> %{data | report_error: message(reason)}
    end
  end

  defp sources(_, _, data), do: data

  def command("connection", values, %{section: :connections} = data, actor) do
    attrs = Map.take(values, ~w(counter_id direct_login secret_ref time_zone include_vat))

    {:handled, Analytics.configure(actor, data.org.id, attrs), gettext("Подключение сохранено."),
     Map.delete(attrs, "secret_ref")}
  end

  def command("goals", values, %{section: :connections, active: active} = data, actor)
      when not is_nil(active) do
    attrs =
      Map.take(values, Enum.map(GrowthLive.goals(), &elem(&1, 1)))
      |> Map.reject(fn {_, value} -> value in [nil, ""] end)

    if id(values["connection"]) == active.id do
      {:handled, Analytics.save_goals(actor, data.org.id, active.id, attrs),
       gettext("Цели сохранены."), %{}}
    else
      {:handled, {:error, :not_found}, nil, %{}}
    end
  end

  def command(
        "disconnect",
        %{"connection" => raw},
        %{section: :connections, active: active} = data,
        actor
      )
      when not is_nil(active) do
    if id(raw) == active.id do
      {:handled, Analytics.disconnect(actor, data.org.id, active.id),
       gettext("Подключение отключено."), %{}}
    else
      {:handled, {:error, :not_found}, nil, %{}}
    end
  end

  def command("import", _, %{section: :sources, selected: %{active: true}} = data, actor) do
    with {:ok, first, last} <- dates(data.from, data.to) do
      {:handled, Analytics.import_costs(actor, data.org.id, first, last, data.selected.id),
       gettext("Запрос на загрузку расходов поставлен в очередь."), %{}}
    else
      {:error, reason} -> {:handled, {:error, reason}, nil, %{}}
    end
  end

  def command(_, _, _, _), do: :ignore

  def dates(from, to) do
    with {:ok, first} <- Date.from_iso8601(from),
         {:ok, last} <- Date.from_iso8601(to),
         true <- Date.compare(first, last) != :gt do
      {:ok, first, last}
    else
      _ -> {:error, :invalid_period}
    end
  end
end
