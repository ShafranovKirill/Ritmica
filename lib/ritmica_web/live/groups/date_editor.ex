defmodule RitmicaWeb.GroupsLive.DateEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]

  import RitmicaWeb.GroupsLive.Workspace,
    only: [refresh_series_editor: 1, trainers: 2, parse_day: 1, local: 2, local: 3, error_text: 2]

  alias Ritmica.Workplace
  alias Ritmica.Organizations.BranchTime, as: Calendar
  alias Ritmica.Scheduling.SeriesPlan
  alias RitmicaWeb.GroupNavigation

  @impl true
  def mount(socket),
    do: {:ok, assign(RitmicaWeb.WorkplaceAuth.guard_events(socket), revision: nil, notice: nil)}

  @impl true
  def update(assigns, socket) do
    socket =
      if assigns.revision != socket.assigns.revision do
        assign(socket,
          draft: defaults(assigns.data),
          preview: [],
          space_preview: [],
          date_error: nil,
          key: Workplace.random_token()
        )
      else
        socket
      end

    {:ok, assign(socket, assigns)}
  end

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh_series_editor(socket)

    socket = if socket.assigns.data, do: command(event, params, socket), else: socket

    if event == "save-dates" && socket.assigns.date_error,
      do: {:noreply, push_event(socket, "editor:invalid", %{id: "group-dates"})},
      else: {:noreply, socket}
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       assign(socket, notice: gettext("Связь с сервером прервалась. Повторите действие."))}
  end

  defp command(
         "create-branch",
         %{"branch" => raw},
         %{assigns: %{data: %{page: :create} = data}} = socket
       ) do
    case Enum.find(data.branches, &(&1.id == id(raw))) do
      %{id: branch} when branch != data.branch.id ->
        push_patch(socket,
          to: GroupNavigation.path(data.org.id, branch, %{"day" => data.day, "create" => "1"})
        )

      _ ->
        socket
    end
  end

  defp command("date-input", params, %{assigns: %{data: %{page: page} = data}} = socket)
       when page in [:create, :series] do
    draft = date_draft(Map.merge(socket.assigns.draft, params))

    draft =
      if params["_target"] == ["service"] do
        service = Enum.find(data.services, &(&1.id == id(draft["service"])))
        Map.put(draft, "capacity", to_string((service && service.capacity) || 1))
      else
        draft
      end

    draft =
      Map.put(
        draft,
        "space_id",
        RitmicaWeb.SpaceField.form_value(data.spaces, service(data, draft), draft["space_id"])
      )

    draft =
      if params["_target"] in [["service"], ["space_id"]],
        do: Map.delete(draft, "spaces"),
        else: draft

    {preview, error} = preview(data, draft)
    reviewed = review_spaces(socket.assigns.actor, data, draft, preview)
    assign(socket, draft: draft, preview: preview, date_error: error, space_preview: reviewed)
  end

  defp command("date-row", %{"index" => index}, %{assigns: %{draft: draft}} = socket) do
    dates = draft["dates"] || []

    dates =
      cond do
        index == "add" and length(dates) < 104 -> dates ++ [""]
        is_integer(id(index)) and length(dates) > 1 -> List.delete_at(dates, id(index) - 1)
        true -> dates
      end

    command("date-input", Map.put(draft, "dates", dates), socket)
  end

  defp command(
         "save-dates",
         params,
         %{assigns: %{data: %{page: page} = data, actor: actor, key: key}} = socket
       )
       when page in [:create, :series] do
    socket = command("date-input", params, socket)
    draft = socket.assigns.draft
    service = service(data, draft)
    trainer = id(draft["trainer"])
    capacity = id(draft["capacity"])

    with nil <- socket.assigns.date_error,
         true <- Enum.any?(trainers(data, service), &(&1.id == trainer)),
         true <- is_integer(capacity) and capacity <= 2_147_483_647 do
      specs = specs(data, draft, socket.assigns.preview)

      case page do
        :create ->
          name = String.trim(draft["name"] || "")

          if String.length(name) in 1..160 do
            case Ritmica.Scheduling.create_group(
                   actor,
                   data.org.id,
                   data.branch.id,
                   service,
                   %{name: name, sessions: specs},
                   key
                 ) do
              {:ok, [series]} -> open_series(socket, series, gettext("Занятия созданы."))
              {:error, reason} -> assign(socket, date_error: error_text(reason, data.branch))
            end
          else
            assign(socket, date_error: gettext("Укажите название длиной до 160 символов."))
          end

        :series ->
          case Ritmica.Scheduling.add_group_dates(
                 actor,
                 data.org.id,
                 data.details.series.id,
                 specs,
                 key
               ) do
            {:ok, _} -> open_series(socket, data.details.series.id, gettext("Даты добавлены."))
            {:error, reason} -> assign(socket, date_error: error_text(reason, data.branch))
          end
      end
    else
      false ->
        assign(socket,
          date_error:
            gettext("Выберите назначенного исполнителя и укажите положительную вместимость.")
        )

      _ ->
        socket
    end
  end

  defp command(_, _, socket), do: socket

  defp open_series(%{assigns: %{revision: revision}} = socket, series, notice) do
    send(self(), {:group_dates_saved, revision, series, notice})

    push_event(socket, "editor:saved", %{id: "group-dates"})
  end

  defp defaults(%{page: page} = data) when page in [:create, :series] do
    last = if page == :series, do: List.last(data.details.dates)
    session = last && last.session
    day = if Date.compare(data.day, data.today) == :lt, do: data.today, else: data.day

    %{
      "mode" => "single",
      "day" => to_string(day),
      "dates" => [to_string(day)],
      "count" => "4",
      "interval" => "1",
      "capacity" => to_string((session && session.capacity) || 1),
      "trainer" => session && to_string(session.performer_id),
      "space_id" => if(session, do: to_string(session.space_id || "")),
      "time" => if(session, do: local(session.starts_at, data.branch, "%H:%M"))
    }
  end

  defp date_draft(params) do
    input =
      params
      |> Map.take(~w(name mode day time count interval capacity trainer service space_id))
      |> Map.filter(fn {_, value} -> is_binary(value) and byte_size(value) <= 1_000 end)

    dates = params |> Map.get("dates", []) |> List.wrap() |> Enum.take(104)

    spaces =
      case params["spaces"] do
        overrides when is_map(overrides) and map_size(overrides) <= 104 -> overrides
        _ -> %{}
      end

    Map.merge(input, %{"dates" => dates, "spaces" => spaces})
  end

  defp review_spaces(actor, data, draft, preview) do
    with service when is_integer(service) <- service(data, draft),
         trainer when is_integer(trainer) <- id(draft["trainer"]),
         capacity when is_integer(capacity) and capacity > 0 <- id(draft["capacity"]),
         [_ | _] <- preview,
         {:ok, results} <-
           Ritmica.Scheduling.preview_group_spaces(
             actor,
             data.org.id,
             data.branch.id,
             data.kind,
             service,
             specs(data, draft, preview),
             []
           ) do
      results
    else
      _ -> []
    end
  end

  defp specs(data, draft, moments) do
    Enum.map(moments, fn moment ->
      day = moment |> Calendar.local_date(data.branch) |> Date.to_iso8601()

      %{
        starts_at: moment,
        performer_id: id(draft["trainer"]),
        capacity: id(draft["capacity"]),
        space_id: id(get_in(draft, ["spaces", day, "space_id"]) || draft["space_id"]),
        occurrence_key: day
      }
    end)
  end

  defp preview(data, draft) do
    with {:ok, time} <- parse_time(draft["time"]),
         {:ok, starts} <- dates(data.branch, draft, time),
         true <- length(Enum.uniq(starts)) == length(starts) do
      {Enum.sort(starts, DateTime), nil}
    else
      false -> {[], gettext("Укажите каждую дату один раз.")}
      {:error, error} -> {[], error_text(error, data.branch)}
    end
  end

  defp dates(branch, %{"mode" => "weekly"} = input, time) do
    SeriesPlan.weekly(
      branch,
      parse_day(input["day"]),
      time,
      id(input["count"]),
      id(input["interval"])
    )
  end

  defp dates(branch, input, time) do
    days = if input["mode"] == "dates", do: input["dates"], else: [input["day"]]
    parsed = Enum.map(days, &parse_day/1)

    if parsed != [] and Enum.all?(parsed, & &1) do
      results = Enum.map(parsed, &{&1, Calendar.local_times(&1, time, branch)})

      case for {day, times} <- results, length(times) != 1, do: day do
        [] -> {:ok, Enum.flat_map(results, &elem(&1, 1))}
        errors -> {:error, {:ambiguous_or_missing_local_time, errors}}
      end
    else
      {:error, :invalid_dates}
    end
  end

  defp parse_time(<<_::binary-size(5)>> = time), do: Time.from_iso8601(time <> ":00")
  defp parse_time(_), do: {:error, :invalid_time}

  defp service(%{page: :series, details: details}, _), do: details.series.service_id
  defp service(_, draft), do: id(draft["service"])
end
