defmodule RitmicaWeb.OperationsLive.AuditRegistry do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.OperationsLive.RegistryFilters, only: [period: 1, time: 2]
  import RitmicaWeb.OperationsLive.AuditCatalog
  alias Ritmica.Audit
  alias RitmicaWeb.OperationsNavigation

  embed_templates("audit_registry.html")

  def load(actor, %{org: org}, %{"record" => raw}) do
    with {:ok, entry} <- detail(actor, org.id, raw) do
      {:ok, %{audit: nil, audit_detail: entry}}
    end
  end

  def load(actor, %{org: org, branches: branches}, params) do
    branch = id(params["filter_branch"])
    branch = if Enum.any?(branches, &(&1.id == branch)), do: branch

    branch = if params["filter_branch"] == "none", do: :none, else: branch

    anonymous =
      case params["actor"] do
        "source:" <> value -> value
        _ -> nil
      end

    filters =
      period(params)
      |> Map.merge(%{
        branch: branch,
        page_size: page_size(params["size"]),
        anonymous: anonymous,
        sort: if(params["sort"] == "oldest", do: :oldest, else: :newest),
        actor: id(params["actor"]),
        operation: if(params["action"] in operations(), do: params["action"]),
        action: if(params["action"] not in operations(), do: params["action"]),
        subject_type: params["subject_type"],
        subject: id(params["subject"]),
        subject_key: if(id(params["subject"]), do: nil, else: subject_key(params["subject"]))
      })
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    offset = min(id(params["object_offset"]) || 0, 2_147_483_647)

    with {:ok, page} <-
           Audit.registry(actor, org.id, filters, parse_audit_cursor(params["before"]), offset) do
      {:ok, %{audit: page, audit_detail: nil}}
    end
  end

  def page_size(raw) do
    size = id(raw)
    if size in Audit.page_sizes(), do: size, else: Ritmica.ListPage.size()
  end

  defp page_params(params, filters), do: Map.merge(Map.take(params, ~w(size)), filters)

  defp subject_key("key:" <> key), do: key
  defp subject_key(value), do: value

  defp actor_options(actors) do
    actors
    |> Enum.map(fn
      {nil, _, source} -> {initiator(source), "source:#{source}"}
      {id, name, _} -> {name || gettext("Автор №%{id}", id: id), to_string(id)}
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp location(_, nil), do: gettext("Без локации")

  defp location(data, id),
    do:
      Enum.find_value(data.branches, gettext("Локация №%{id}", id: id), &(&1.id == id && &1.name))

  defp options_path(data, params, offset) do
    path(data.org.id, data.branch.id, Map.put(params, "object_offset", offset))
  end

  defp subject_options(data) do
    options =
      Enum.map(data.audit.options.subjects, fn {type, id, key} ->
        {subject_name(data, type, id, key), if(id, do: to_string(id), else: "key:#{key}")}
      end)

    counts = Enum.frequencies_by(options, &elem(&1, 0))

    options
    |> Enum.map(fn {label, id} ->
      if counts[label] > 1, do: {"#{label} №#{id}", id}, else: {label, id}
    end)
    |> Enum.sort()
  end

  defp detail_name(data, entry) do
    case entry.subject_name do
      {name, _date} ->
        name

      nil when entry.subject_type == "organization" ->
        data.org.name

      nil
      when entry.subject_type in [
             "account",
             "branch_panel",
             "dashboard_layout",
             "branch_overview_layout"
           ] and entry.actor_id == entry.subject ->
        nil

      nil ->
        if entry.subject,
          do: "#{subject_label(entry.subject_type)} №#{entry.subject}",
          else: entry.subject_key

      name ->
        name
    end
  end

  defp subject_name(data, type, id, key) do
    name =
      case data.audit.names[{type, id}] do
        {name, date} ->
          "#{name}, #{time(date, data.branch.time_zone)}"

        nil when type == "organization" ->
          data.org.name

        nil
        when type in ["account", "branch_panel", "dashboard_layout", "branch_overview_layout"] and
               is_integer(id) ->
          Enum.find_value(data.audit.options.actors, fn {actor, name, _} ->
            actor == id && name
          end)

        value ->
          value
      end

    cond do
      name -> name
      id -> "#{subject_label(type)} №#{id}"
      key -> "#{subject_label(type)} #{key}"
      true -> subject_label(type)
    end
  end

  defp object_path(data, entry, params) do
    path(
      data.org.id,
      data.branch.id,
      page_params(params, %{
        "subject_type" => entry.subject_type,
        "subject" => entry.subject || "key:#{entry.subject_key}",
        "all_dates" => "1"
      })
    )
  end

  defp detail(actor, org, raw) do
    case String.split(raw, ":", parts: 2) do
      [source, raw_id] when source in ["audit", "visit"] ->
        case id(raw_id) do
          nil -> {:ok, nil}
          id -> Audit.detail(actor, org, source, id)
        end

      _ ->
        {:ok, nil}
    end
  end

  defp path(org, branch, params), do: OperationsNavigation.path(org, :audit, branch, params)

  defp next_cursor(%{next: {date, source, id}}),
    do: %{"before" => "#{DateTime.to_unix(date, :microsecond)}:#{source}:#{id}"}

  defp next_cursor(_), do: nil

  defp parse_audit_cursor(raw) when is_binary(raw) and byte_size(raw) <= 50 do
    with [time, source, number] when source in ["audit", "visit"] <- String.split(raw, ":"),
         {value, ""} <- Integer.parse(time),
         {:ok, date} <- DateTime.from_unix(value, :microsecond),
         event when is_integer(event) <- id(number) do
      {date, source, event}
    else
      _ -> nil
    end
  end

  defp parse_audit_cursor(_), do: nil
end
