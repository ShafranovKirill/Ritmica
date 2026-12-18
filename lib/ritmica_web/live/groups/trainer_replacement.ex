defmodule RitmicaWeb.GroupsLive.TrainerReplacement do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1, id: 1]

  import RitmicaWeb.GroupsLive.Workspace,
    only: [refresh_series_editor: 1, trainers: 2, upcoming?: 1, local: 2, error_text: 2]

  alias Ritmica.Organizations.BranchTime, as: Calendar

  @impl true
  def mount(socket),
    do:
      {:ok, assign(RitmicaWeb.WorkplaceAuth.guard_events(socket), replacement: nil, notice: nil)}

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh_series_editor(socket)

    if socket.assigns.data,
      do: {:noreply, command(event, params, socket)},
      else: {:noreply, socket}
  rescue
    DBConnection.ConnectionError ->
      {:noreply,
       assign(socket, notice: gettext("Связь с сервером прервалась. Повторите действие."))}
  end

  defp command(
         "replace-preview",
         %{"session" => raw, "scope" => scope, "trainer" => value},
         %{assigns: %{data: %{page: :series, details: details} = data}} = socket
       ) do
    with %{session: session} <-
           Enum.find(details.dates, &(&1.session.id == id(raw) and upcoming?(&1.session))),
         true <- allowed_selection?(socket.assigns, session.id, scope),
         trainer when not is_nil(trainer) <-
           Enum.find(trainers(data, details.series.service_id), &(&1.id == id(value))),
         true <- scope in ["one", "following"] do
      date = Calendar.local_date(session.starts_at, data.branch)
      selection = if scope == "following", do: {:from, date}, else: {:session, session.id}

      dates =
        Enum.filter(details.dates, fn %{session: row} ->
          upcoming?(row) and
            (row.id == session.id or
               (scope == "following" and
                  Date.compare(Calendar.local_date(row.starts_at, data.branch), date) != :lt))
        end)

      assign(socket,
        replacement: %{selection: selection, trainer: trainer, dates: dates},
        notice: nil
      )
    else
      _ ->
        assign(socket,
          replacement: nil,
          notice: gettext("Выберите предстоящее занятие и нового исполнителя.")
        )
    end
  end

  defp command("replace-dismiss", _, socket), do: assign(socket, replacement: nil)

  defp command(
         "replace-confirm",
         _,
         %{
           assigns: %{
             data: %{page: :series} = data,
             actor: actor,
             replacement: %{selection: selection, trainer: trainer, dates: dates}
           }
         } = socket
       ) do
    expected = Enum.map(dates, & &1.session.id)

    case Ritmica.Scheduling.replace_group_trainer(
           actor,
           data.org.id,
           data.details.series.id,
           {selection, expected},
           trainer.id
         ) do
      {:ok, _} ->
        send(self(), {:group_trainer_replaced, socket.assigns.revision})

        socket
        |> refresh_series_editor()
        |> assign(replacement: nil, notice: gettext("Исполнитель заменён."))
        |> push_event("editor:saved", %{id: "group-replacement", reset: true})

      {:error, reason} ->
        assign(socket, replacement: nil, notice: error_text(reason, data.branch))
    end
  end

  defp command(_, _, socket), do: socket

  defp single_session(assigns) do
    id = id(assigns.params["replace_session"])
    Enum.find(assigns.data.details.dates, &(&1.session.id == id and upcoming?(&1.session)))
  end

  defp allowed_selection?(assigns, id, scope) do
    case single_session(assigns) do
      nil -> is_nil(assigns.params["replace_session"])
      %{session: %{id: ^id}} -> scope == "one"
      _ -> false
    end
  end
end
