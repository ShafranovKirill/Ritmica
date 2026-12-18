defmodule RitmicaWeb.BranchPanelLive do
  @moduledoc false
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.{BranchPanel}
  alias RitmicaWeb.WorkplaceSidebar

  @impl true
  def update(assigns, socket) do
    %{actor: actor, organization: org, branch: branch} = assigns
    destinations = WorkplaceSidebar.branch_destinations(org, branch)
    defaults = WorkplaceSidebar.panel_defaults(destinations)
    preferences = BranchPanel.read(actor, org.id, branch.id, defaults)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(
       destinations: destinations,
       defaults: defaults,
       panel_preferences: preferences,
       panel_error: nil
     )}
  end

  @impl true
  def render(assigns), do: WorkplaceSidebar.sidebar_contents(assigns)

  @impl true
  def handle_event("panel-toggle", %{"enabled" => enabled}, socket)
      when enabled in ["true", "false"] do
    save(socket, {:enable, enabled == "true"})
  end

  def handle_event("panel-remove", %{"key" => key}, socket), do: favorite(socket, key, false)

  def handle_event("panel-favorite", %{"key" => key, "selected" => value}, socket)
      when value in ["true", "false"], do: favorite(socket, key, value == "true")

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp favorite(socket, key, selected) do
    if List.keymember?(socket.assigns.destinations, key, 0) do
      save(socket, {:favorite, key, selected})
    else
      {:noreply, socket}
    end
  end

  defp save(socket, action) do
    %{actor: actor, work_token: token, organization: org, branch: branch, defaults: defaults} =
      socket.assigns

    case RitmicaWeb.WorkplaceAuth.current(token, "staff", actor) do
      {:ok, _} ->
        case BranchPanel.update(actor, org.id, branch.id, defaults, action) do
          {:ok, prefs} ->
            {:noreply, assign(socket, panel_preferences: prefs, panel_error: nil)}

          {:error, _} ->
            {:noreply,
             assign(
               socket,
               :panel_error,
               gettext("Не удалось сохранить настройки быстрой панели.")
             )}
        end

      _ ->
        {:noreply, RitmicaWeb.WorkplaceAuth.expired(socket)}
    end
  end
end
