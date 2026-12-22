defmodule RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleReview do
  @moduledoc false
  import Phoenix.Component
  alias Ritmica.Organizations.BranchTime
  import RitmicaWeb.GroupsLive.ScheduleEditor.ScheduleDraft
  import RitmicaWeb.GroupsLive.ScheduleEditor.Recurrence

  def review("exclude", %{"day" => day}, socket) do
    case Date.from_iso8601(day) do
      {:ok, value} ->
        if value in socket.assigns.conflict_dates do
          {:noreply,
           socket
           |> update(:exclusions, &Enum.uniq([value | &1]))
           |> assign(
             error: nil,
             review: if(socket.assigns.review, do: Map.delete(socket.assigns.review, value))
           )
           |> update(:conflict_dates, &List.delete(&1, value))}
        else
          {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def review("restore", %{"day" => day}, socket) do
    {:noreply,
     socket
     |> assign(error: nil, conflict_dates: [], review: nil)
     |> update(:exclusions, &Enum.reject(&1, fn d -> to_string(d) == day end))}
  end

  def review("check-schedule", _, socket) do
    a = socket.assigns

    with %{id: service} <- chosen_service(a.catalog, a.draft),
         {:ok, sessions} <- occurrences(a, a.catalog, service) do
      excluded =
        if a.action == "edit" do
          Enum.map(a.source.dates, & &1.session.id)
        else
          []
        end

      case Ritmica.Scheduling.preview_group_spaces(
             a.actor,
             a.org.id,
             a.branch.id,
             a.kind,
             service,
             sessions,
             %{exclude_sessions: excluded, customers: Enum.map(a.customers, & &1.id)}
           ) do
        {:ok, preview} ->
          conflicts =
            for row <- preview,
                row.error,
                do: {BranchTime.local_date(row.starts_at, a.branch), row.error}

          {:noreply,
           assign(socket,
             review: Map.new(conflicts),
             conflict_dates: Enum.map(conflicts, &elem(&1, 0)),
             error: nil
           )}

        error ->
          {:error, error}
      end
    else
      error -> {:error, error}
    end
  end

  def review(_, _, socket), do: {:noreply, socket}
end
