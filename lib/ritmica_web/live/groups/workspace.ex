defmodule RitmicaWeb.GroupsLive.Workspace do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  import Phoenix.Component, only: [assign: 2]
  import RitmicaWeb.AdminFields, only: [id: 1]

  alias Ritmica.{Access, Catalog, Organizations, ShiftCancellations}
  alias Ritmica.Scheduling.{Groups, Journal}
  alias RitmicaWeb.GroupsLive

  def refresh(%{assigns: %{actor: actor, params: params}} = socket) do
    params = Map.put(params, "schedule_filters", socket.assigns[:schedule_filters] || %{})

    kind =
      if socket.assigns[:live_action] == :personal_schedule ||
           match?(%{kind: :personal}, socket.assigns[:data]),
         do: :personal,
         else: :group

    result =
      case socket.assigns do
        %{drawer_base: base, data: %{org: org, branch: branch, details: details}}
        when is_binary(base) ->
          session(actor, org.id, branch.id, details.session.id, kind, params)

        _ ->
          load(actor, params, kind)
      end

    case result do
      {:ok, data} -> assign(socket, data: data)
      {:error, reason} -> assign(socket, data: nil, notice: message(reason))
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, notice: gettext("Не удалось загрузить занятия."))
  end

  def refresh_series_editor(socket) do
    socket = refresh(socket)

    case socket.assigns.data do
      %{page: :create} -> socket
      data -> assign(socket, data: series_editor(data))
    end
  end

  def series_editor(%{group_series: %{details: details, catalog: catalog}} = data)
      when is_map(catalog),
      do: data |> Map.merge(catalog) |> Map.merge(%{page: :series, details: details})

  def series_editor(_), do: nil

  defp load(actor, params, kind) do
    org_id = id(params["org"])
    branch_id = id(params["branch"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <- GroupsLive.available?(org, kind),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         %{} = branch <- Enum.find(branches, &(&1.id == branch_id)) do
      today = branch.time_zone |> DateTime.now!() |> DateTime.to_date()
      day = parse_day(params["day"]) || today

      data = %{
        org: org,
        kind: kind,
        branch: branch,
        branches: branches,
        spaces: spaces(actor, org, branch),
        schedule_context: Map.take(params, ~w(filters sort)),
        today: today,
        day: Date.beginning_of_week(day)
      }

      load_page(actor, data, params)
    else
      _ -> {:error, :not_found}
    end
  end

  def creation(actor, org, branch, kind \\ :group) do
    with true <- GroupsLive.can_schedule?(org, kind),
         {:ok, catalog} <- catalog(actor, %{org: org, branch: branch}),
         {:ok, categories} <- Catalog.branch_categories(actor, org.id, branch.id) do
      service_type = if kind == :personal, do: "individual", else: "group"

      services =
        for service <- catalog.services,
            service.service_type == service_type,
            do: Map.take(service, [:id, :category_id, :name, :duration_minutes, :capacity])

      {:ok, %{catalog | services: services} |> Map.put(:categories, categories)}
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  def session(actor, org, branch, id, kind, params) do
    params =
      params
      |> Map.take(~w(day operation))
      |> Map.merge(%{
        "org" => to_string(org),
        "branch" => to_string(branch),
        "session" => to_string(id)
      })

    load(actor, params, kind)
  end

  defp load_page(actor, data, %{"session" => raw} = params) do
    with session_id when is_integer(session_id) <- id(raw),
         {:ok, details} <-
           Groups.session(actor, data.org.id, data.branch.id, session_id, data.kind) do
      operation = operation(actor, data.org.id, session_id, id(params["operation"]))

      {:ok, Map.merge(data, %{page: :session, details: details, operation: operation})}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp load_page(actor, %{org: org} = data, params) do
    if GroupsLive.manager?(org) do
      case params do
        %{"create" => "1"} ->
          if data.kind == :group or GroupsLive.can_create_schedule?(org, :personal) do
            with {:ok, lists} <- catalog(actor, data),
                 do: {:ok, Map.merge(data, Map.put(lists, :page, :create))}
          else
            {:error, :forbidden}
          end

        _ ->
          raw = group_series_param(data, params)

          with {:ok, list} <- load_list(actor, data, params, raw) do
            case group_series(actor, data, raw) do
              {:ok, series} ->
                {:ok, Map.put(list, :group_series, series)}

              {:error, reason}
              when reason in [:not_found, :forbidden] and is_map_key(params, "record") ->
                {:ok, Map.put(list, :group_series, nil)}

              error ->
                error
            end
          end
      end
    else
      {:error, :forbidden}
    end
  end

  defp load_list(actor, %{org: org, branch: branch} = data, params, group_series) do
    if GroupsLive.pro_schedule?(org) do
      day = parse_day(params["day"]) || data.today
      filters = Map.put(params["schedule_filters"] || %{}, :day, day)

      with {:ok, schedules} <-
             Groups.schedules(
               actor,
               org.id,
               branch.id,
               filters,
               data.kind,
               {:page, params["schedule_page"]}
             ),
           {:ok, trainers} <- Groups.schedule_trainers(actor, org.id, branch.id, data.kind) do
        source =
          if is_nil(group_series), do: schedule_source(actor, org, branch, params, data.kind)

        {:ok,
         Map.merge(data, %{
           page: :list,
           day: day,
           trainers: trainers,
           schedules: schedules.rows,
           schedule_page: schedules,
           schedule_source: source
         })}
      end
    else
      space_id = (params["schedule_filters"] || %{})[:space_id]

      sort = if params["sort"] in ~w(name date), do: params["sort"], else: ""

      with {:ok, page} <-
             Groups.list(
               actor,
               org.id,
               branch.id,
               data.day,
               space_id,
               {:page, params["schedule_page"], sort}
             ),
           do:
             {:ok,
              Map.merge(data, %{
                page: :list,
                rows: page.rows,
                schedule_page: page,
                weekly_sort: sort,
                filtered_space_id: space_id
              })}
    end
  end

  defp group_series_param(_, %{"series" => raw}), do: raw

  defp group_series_param(%{kind: :group, org: org}, %{"schedule" => "edit", "source" => raw}) do
    if GroupsLive.pro_schedule?(org), do: raw
  end

  defp group_series_param(_, _), do: nil

  defp group_series(_, _, nil), do: {:ok, nil}

  defp group_series(actor, %{org: org, branch: branch, kind: kind} = data, raw) do
    with series when is_integer(series) <- id(raw),
         {:ok, details} <- Groups.series(actor, org.id, branch.id, series, kind) do
      tools =
        if kind == :group && Ritmica.Scheduling.Windows.can_place_groups?(org) do
          case catalog(actor, data) do
            {:ok, result} -> result
            _ -> nil
          end
        end

      {:ok, %{details: details, catalog: tools}}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp schedule_source(actor, org, branch, %{"schedule" => action, "source" => raw}, kind)
       when action in ["copy", "edit"] do
    with true <-
           if(action == "copy",
             do: GroupsLive.can_create_schedule?(org, kind),
             else: GroupsLive.can_schedule?(org, kind)
           ),
         source when is_integer(source) <- id(raw),
         {:ok, details} <- Groups.series(actor, org.id, branch.id, source, kind) do
      details
    else
      _ -> nil
    end
  end

  defp schedule_source(actor, org, branch, %{"delete" => source}, kind),
    do: schedule_source(actor, org, branch, %{"schedule" => "edit", "source" => source}, kind)

  defp schedule_source(actor, org, branch, %{"schedule" => "dates", "source" => raw}, :personal) do
    with source when is_integer(source) <- id(raw),
         {:ok, details} <- Groups.series(actor, org.id, branch.id, source, :personal) do
      details
    else
      _ -> nil
    end
  end

  defp schedule_source(_, _, _, _, _), do: nil

  defp catalog(actor, data) do
    with {:ok, services} <- Catalog.branch_services(actor, data.org.id, data.branch.id),
         {:ok, people} <- Journal.performers(actor, data.org.id, data.branch.id),
         {:ok, offers} <- Catalog.list_offerings(actor, data.org.id, data.branch.id) do
      {:ok, %{services: services, people: people, offers: offers}}
    end
  end

  defp operation(actor, org, session, nil) do
    case ShiftCancellations.session_operation(actor, org, session) do
      {:ok, id} when is_integer(id) -> operation(actor, org, session, id)
      _ -> nil
    end
  end

  defp operation(actor, org, session, id) do
    case ShiftCancellations.progress(actor, org, id) do
      {:ok, %{cancellation: %{session_id: ^session, status: :preview, actor_id: owner}}}
      when owner != actor ->
        nil

      {:ok, %{cancellation: %{session_id: ^session}} = progress} ->
        progress

      _ ->
        nil
    end
  end

  def parse_day(raw) when is_binary(raw) do
    case Date.from_iso8601(raw) do
      {:ok, %Date{year: year} = day} when year in 1900..9800 -> day
      _ -> nil
    end
  end

  def parse_day(_), do: nil

  def trainers(data, service) do
    ids =
      MapSet.new(for offer <- data.offers, offer.service_id == service, do: offer.performer_id)

    Enum.filter(data.people, &MapSet.member?(ids, &1.id))
  end

  def upcoming?(session),
    do:
      is_nil(session.cancelled_at) &&
        DateTime.compare(session.starts_at, DateTime.utc_now()) == :gt

  def local(datetime, branch, format \\ "%d.%m.%Y %H:%M"),
    do: RitmicaWeb.Values.local(datetime, branch.time_zone, format)

  def spaces(actor, org, branch) do
    case Ritmica.Spaces.list_spaces(actor, org.id, branch.id) do
      {:ok, spaces} -> spaces
      _ -> []
    end
  end

  def error_text({:unavailable, dates}, branch) when is_list(dates),
    do:
      gettext("Исполнитель недоступен или дата уже есть в серии: ") <>
        Enum.map_join(dates, ", ", &local(&1, branch))

  def error_text({:ambiguous_or_missing_local_time, dates}, _),
    do:
      gettext("Выберите другое местное время для дат: ") <>
        Enum.map_join(dates, ", ", &to_string/1)

  def error_text(error, _), do: message(error)

  def message({:space, reason}) when is_binary(reason), do: reason

  def message(reason) when reason in [:not_found, :forbidden, :block_disabled],
    do: gettext("Занятия недоступны.")

  def message(reason) when reason in [:invalid_time, :invalid_format],
    do: gettext("Укажите время начала.")

  def message(:invalid_dates), do: gettext("Заполните даты занятий.")

  def message(:invalid_recurrence),
    do: gettext("Проверьте дату начала, интервал и число занятий.")

  def message(:invalid_reason), do: gettext("Укажите причину отмены.")
  def message(:invalid_code), do: gettext("Проверьте код или запросите новый.")
  def message(:invalid_transition), do: gettext("Отмена уже началась или занятие закрыто.")

  def message(:stale_selection),
    do: gettext("Даты изменились. Проверьте список и подтвердите замену заново.")

  def message({:stale, _}), do: gettext("Визит изменился. Состав обновлён.")
  def message(:command_unavailable), do: gettext("Действие недоступно в текущее время.")
  def message(%Ecto.Changeset{}), do: gettext("Проверьте заполнение полей.")
  def message(_), do: gettext("Не удалось выполнить действие. Проверьте данные и повторите.")

  def in_groups(data, actor, fun, lock \\ "FOR SHARE")

  def in_groups(%{kind: :personal} = data, actor, fun, lock),
    do: Access.run_locked(actor, data.org.id, :journal, lock, fn _ -> fun.() end)

  def in_groups(data, actor, fun, lock),
    do: Access.run_in_block(actor, data.org.id, :member, :group_classes, fn _ -> fun.() end, lock)
end
