defmodule RitmicaWeb.BranchPanelLive do
  @moduledoc false
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.{BranchPanel, Workplace}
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

    case Workplace.authenticate(token, "staff") do
      {:ok, %{account_id: ^actor}} ->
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
        {:noreply, redirect(socket, to: "/admin/sign-in")}
    end
  end

  attr(:current, :string, required: true)
  attr(:favorites, :list, required: true)

  def star(assigns) do
    active = assigns.current in assigns.favorites
    label = if active, do: gettext("Убрать из избранного"), else: gettext("Добавить в избранное")
    assigns = assign(assigns, active: active, label: label)

    ~H"""
    <.portal id="branch-panel-star-portal" target="#branch-panel-header" container="span">
      <SaladUI.Button.button id="branch-panel-star" type="button" variant="ghost"
        class="branch-header-star" phx-click="panel-favorite" phx-target="#workplace-sidebar"
        phx-value-key={@current} phx-value-selected={to_string(!@active)}
        aria-pressed={to_string(@active)} aria-label={@label} data-tooltip={@label}>
        <svg viewBox="0 0 24 24" width="19" height="19" aria-hidden="true"
          fill={if @active, do: "currentColor", else: "none"} stroke="currentColor"
          stroke-width="1.7" stroke-linejoin="round"><path d="m12 3 2.8 5.7 6.3.9-4.6 4.5 1.1 6.3-5.6-3-5.6 3 1.1-6.3L3 9.6l6.2-.9Z" /></svg>
      </SaladUI.Button.button>
    </.portal>
    """
  end
end
