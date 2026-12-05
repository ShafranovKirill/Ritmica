defmodule RitmicaWeb.WorkplacePickerLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false
  import RitmicaWeb.JournalPaths, only: [journal_path: 3]
  import RitmicaWeb.WorkplaceScope
  alias Ritmica.{Organizations, Identity}
  alias RitmicaWeb.WorkplaceLayout

  @impl true
  def mount(_, session, socket),
    do: {:ok, assign(socket, invite_token: session["workplace_invite"])}

  @impl true
  def handle_params(params, _, socket), do: {:noreply, refresh(assign(socket, params: params))}
  @impl true
  def handle_event("retry", _, socket), do: {:noreply, refresh(socket)}
  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    socket =
      assign(socket,
        organization: nil,
        branches: [],
        organizations: [],
        invitation: nil,
        error: nil
      )

    if authenticated?(socket) do
      case Organizations.list_for_account(socket.assigns.actor) do
        {:ok, organizations} ->
          load(
            assign(socket, organizations: organizations),
            socket.assigns.live_action,
            socket.assigns.params
          )

        _ ->
          assign(socket, error: :read)
      end
    else
      redirect(socket, to: "/admin/sign-in")
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket,
        organization: nil,
        branches: [],
        organizations: [],
        invitation: nil,
        error: :read
      )
  end

  defp load(socket, :organizations, _) do
    %{actor: actor, organizations: organizations, invite_token: token} = socket.assigns
    invitation = if is_binary(token), do: Identity.invitation_details(actor, token)
    socket = assign(socket, invitation: invitation)

    case {organizations, invitation} do
      {[%{id: org}], nil} ->
        redirect(socket, to: organization_entry_path(actor, org))

      _ ->
        socket
    end
  end

  defp load(socket, :branches, %{"org" => raw_org}) do
    with {:ok, organization, branches} <- context(socket, raw_org) do
      assign(socket, organization: organization, branches: branches)
    else
      _ -> assign(socket, error: :access)
    end
  end
end
