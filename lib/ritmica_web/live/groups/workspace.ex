defmodule RitmicaWeb.GroupsLive.Workspace do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [redirect: 2]
  import RitmicaWeb.AdminFields, only: [id: 1]

  alias Ritmica.{Access, Catalog, Notes, Organizations, ShiftCancellations, Workplace}
  alias Ritmica.Scheduling.{Groups, Journal}
  alias RitmicaWeb.GroupsLive

  def refresh(%{assigns: %{actor: actor, work_token: token, params: params}} = socket) do
    case Workplace.authenticate(token, "staff") do
      {:ok, %{account_id: ^actor}} ->
        case load(actor, params) do
          {:ok, data} -> assign(socket, data: data)
          {:error, reason} -> assign(socket, data: nil, notice: message(reason))
        end

      _ ->
        socket |> assign(data: nil) |> redirect(to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, notice: gettext("Не удалось загрузить занятия."))
  end

  defp load(actor, params) do
    org_id = id(params["org"])
    branch_id = id(params["branch"])

    with {:ok, orgs} <- Organizations.list_for_account(actor),
         %{enabled_blocks: blocks} = org <- Enum.find(orgs, &(&1.id == org_id)),
         true <- :group_classes in blocks,
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         %{} = branch <- Enum.find(branches, &(&1.id == branch_id)) do
      today = branch.time_zone |> DateTime.now!() |> DateTime.to_date()
      day = parse_day(params["day"]) || today

      data = %{
        org: org,
        branch: branch,
        branches: branches,
        today: today,
        day: Date.beginning_of_week(day)
      }

      load_page(actor, data, params)
    else
      _ -> {:error, :not_found}
    end
  end

  defp load_page(actor, data, %{"session" => raw} = params) do
    with session_id when is_integer(session_id) <- id(raw),
         {:ok, details} <- Groups.session(actor, data.org.id, data.branch.id, session_id),
         {:ok, notes} <- session_notes(actor, data.org, session_id) do
      operation = operation(actor, data.org.id, session_id, id(params["operation"]))

      {:ok,
       Map.merge(data, %{page: :session, details: details, notes: notes, operation: operation})}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp load_page(actor, %{org: org, branch: branch} = data, params) do
    if GroupsLive.manager?(org) do
      case params do
        %{"series" => raw} ->
          with series when is_integer(series) <- id(raw),
               {:ok, details} <- Groups.series(actor, org.id, branch.id, series),
               {:ok, lists} <- catalog(actor, data) do
            {:ok, Map.merge(data, Map.merge(lists, %{page: :series, details: details}))}
          else
            nil -> {:error, :not_found}
            error -> error
          end

        %{"create" => "1"} ->
          with {:ok, lists} <- catalog(actor, data),
               do: {:ok, Map.merge(data, Map.put(lists, :page, :create))}

        _ ->
          with {:ok, rows} <- Groups.list(actor, org.id, branch.id, data.day),
               do: {:ok, Map.merge(data, %{page: :list, rows: rows})}
      end
    else
      {:error, :forbidden}
    end
  end

  defp session_notes(actor, org, id) do
    if Ritmica.Permissions.available?(org, :notes),
      do: Notes.session_notes(actor, org.id, id),
      else: {:ok, []}
  end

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
    do: datetime |> DateTime.shift_zone!(branch.time_zone) |> Elixir.Calendar.strftime(format)

  def error_text({:unavailable, dates}, branch) when is_list(dates),
    do:
      gettext("Тренер недоступен или дата уже есть в серии: ") <>
        Enum.map_join(dates, ", ", &local(&1, branch))

  def error_text({:ambiguous_or_missing_local_time, dates}, _),
    do:
      gettext("Выберите другое местное время для дат: ") <>
        Enum.map_join(dates, ", ", &to_string/1)

  def error_text(error, _), do: message(error)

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

  def in_groups(data, actor, fun, lock \\ "FOR SHARE"),
    do: Access.run_in_block(actor, data.org.id, :member, :group_classes, fn _ -> fun.() end, lock)
end
