defmodule RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleReview do
  @moduledoc false
  import Phoenix.Component
  import RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleDraft
  import RitmicaWeb.GroupsLive.ScheduleEditor.Recurrence
  alias Ritmica.Scheduling.Groups

  def review("exclude", %{"day" => day}, socket) do
    case Date.from_iso8601(day) do
      {:ok, value} ->
        if value in socket.assigns.conflict_dates do
          {:noreply,
           socket
           |> update(:exclusions, &Enum.uniq([value | &1]))
           |> update(:conflict_dates, &List.delete(&1, value))}
        else
          {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def review("restore", %{"day" => day}, socket) do
    {:noreply, update(socket, :exclusions, &Enum.reject(&1, fn d -> to_string(d) == day end))}
  end

  def review("preview-spaces", _, socket) do
    a = occurrence_draft(socket.assigns)

    with %{id: service} <- chosen_service(a.catalog, a.draft),
         {:ok, sessions, _breaks} <- occurrences(a, a.catalog, service) do
      excluded =
        if a.action == "edit" do
          Enum.map(a.source.dates, & &1.session.id)
        else
          []
        end

      case Groups.preview_spaces(
             a.actor,
             a.org.id,
             a.branch.id,
             a.kind,
             service,
             sessions,
             excluded
           ) do
        {:ok, preview} ->
          {:noreply, assign(socket, space_preview: preview, space_reviewed?: true, error: nil)}

        error ->
          {:error, error}
      end
    else
      error -> {:error, error}
    end
  end

  def review(_, _, socket), do: {:noreply, socket}
end
