defmodule RitmicaWeb.WorkplacePickerLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false
  import RitmicaWeb.WorkplaceScope
  alias Ritmica.{Organizations, Identity}
  alias Ritmica.Organizations.OwnerSetup
  alias RitmicaWeb.WorkplaceLayout

  @impl true
  def mount(_, session, socket),
    do: {:ok, assign(socket, invite_token: session["workplace_invite"])}

  @impl true
  def handle_params(params, _, socket), do: {:noreply, refresh(assign(socket, params: params))}
  @impl true
  def handle_event("retry", _, socket), do: {:noreply, refresh(socket)}

  def handle_event(
        "owner-setup",
        params,
        %{assigns: %{setup: %{setup_revision: rev} = setup, organization: org, actor: actor}} =
          socket
      ) do
    if authenticated?(socket) do
      result =
        case setup.setup_step do
          :mode -> OwnerSetup.select_mode(actor, org.id, rev, params["mode"])
          :profile -> OwnerSetup.finish(actor, org.id, rev, params)
        end

      case result do
        {:ok, %{setup_step: :complete}} ->
          {:noreply,
           redirect(socket,
             to:
               if(org.mode == :master,
                 do: RitmicaWeb.NetworkWorkspace.path(org.id, :services, nil),
                 else: "/admin/organizations/#{org.id}"
               )
           )}

        {:ok, _} ->
          {:noreply, refresh(socket)}

        {:error, %Ecto.Changeset{}} = err ->
          {:noreply,
           assign(socket,
             values:
               Map.take(
                 params,
                 ~w(name country director email phone tax_id logo_url owner_kind time_zone)
               ),
             errors: RitmicaWeb.AdminFields.errors(err)
           )}

        _ ->
          {:noreply,
           refresh(socket)
           |> put_flash(:error, gettext("Данные изменились. Проверьте текущий шаг."))}
      end
    else
      {:noreply, refresh(socket)}
    end
  end

  def handle_event("owner-setup", _, socket), do: {:noreply, refresh(socket)}
  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    socket =
      assign(socket,
        setup: nil,
        values: %{},
        errors: %{},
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

  defp load(socket, :entry, _) do
    %{actor: actor, organizations: organizations, invite_token: token} = socket.assigns
    invitation = if is_binary(token), do: Identity.invitation_details(actor, token)

    cond do
      invitation -> assign(socket, invitation: invitation)
      target = entry_path(actor, organizations) -> redirect(socket, to: target)
      true -> socket
    end
  end

  defp load(socket, :branches, %{"org" => raw_org}) do
    with {:ok, organization, branches} <- context(socket, raw_org) do
      entries =
        for branch <- branches,
            path = branch_entry_path(organization, branch.id),
            do: {branch, path}

      setup =
        if Map.get(organization, :setup_pending) do
          case OwnerSetup.get(socket.assigns.actor, organization.id) do
            {:ok, profile} -> profile
            _ -> nil
          end
        end

      assign(socket,
        organization: organization,
        branches: branches,
        entries: entries,
        setup: setup
      )
    else
      _ -> assign(socket, error: :access)
    end
  end
end
