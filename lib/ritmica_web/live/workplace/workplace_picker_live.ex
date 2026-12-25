defmodule RitmicaWeb.WorkplacePickerLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false
  import RitmicaWeb.WorkplaceScope
  alias Ritmica.{Catalog, Identity, Organizations, Scheduling}
  alias RitmicaWeb.{SetupNavigation, WorkplaceLayout}

  @impl true
  def mount(_, session, socket),
    do:
      {:ok,
       socket
       |> assign(invite_token: session["workplace_invite"])
       |> allow_upload(:owner_logo,
         accept: ~w(.png .jpg .jpeg .webp),
         max_entries: 1,
         max_file_size: 5 * 1024 * 1024
       )}

  @impl true
  def handle_params(params, _, socket), do: {:noreply, refresh(assign(socket, params: params))}
  @impl true
  def handle_event("retry", _, socket), do: {:noreply, refresh(socket)}

  def handle_event("profile-change", params, socket),
    do: {:noreply, assign(socket, values: Map.drop(params, ["_target", "_csrf_token"]))}

  def handle_event("setup-location", %{"location" => raw}, socket) do
    with %{setup_panel: true, organization: %{id: org}, branches: branches} <- socket.assigns,
         {:ok, id} <- id_param(raw),
         true <- Enum.any?(branches, &(&1.id == id)) do
      {:noreply, push_patch(socket, to: SetupNavigation.path(org, id))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel-logo", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :owner_logo, ref)}

  def handle_event(
        "owner-setup",
        params,
        %{
          assigns: %{
            setup: %{setup_revision: rev, setup_step: :profile},
            organization: org,
            actor: actor
          }
        } =
          socket
      ) do
    result = finish_profile(socket, actor, org.id, rev, params)

    case result do
      {:ok, %{setup_step: :complete}} ->
        {:noreply, push_patch(socket, to: SetupNavigation.path(org.id), replace: true)}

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
  end

  def handle_event("owner-setup", _, socket), do: {:noreply, refresh(socket)}
  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  defp finish_profile(socket, actor, org, rev, params) do
    case socket.assigns.uploads.owner_logo.entries do
      [] ->
        Ritmica.Organizations.finish_setup(actor, org, rev, params)

      [%{valid?: true, done?: true}] ->
        [result] =
          consume_uploaded_entries(socket, :owner_logo, fn %{path: path}, _ ->
            result =
              Ritmica.Organizations.finish_setup(
                actor,
                org,
                rev,
                Map.put(params, "logo_data", File.read!(path))
              )

            if match?({:ok, _}, result), do: {:ok, result}, else: {:postpone, result}
          end)

        result

      _ ->
        {:error,
         Ecto.Changeset.add_error(
           Ecto.Changeset.change({%{}, %{logo_url: :string}}),
           :logo_url,
           "invalid image"
         )}
    end
  end

  defp refresh(socket) do
    socket
    |> clear()
    |> load_organizations()
  end

  defp clear(socket) do
    assign(socket,
      setup: nil,
      setup_panel: false,
      setup_catalog: nil,
      setup_time: nil,
      setup_branch: nil,
      values: %{},
      errors: %{},
      organization: nil,
      branches: [],
      organizations: [],
      invitation: nil,
      error: nil
    )
  end

  defp load_organizations(socket) do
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
  rescue
    DBConnection.ConnectionError ->
      assign(socket, error: :read)
  end

  defp load(socket, :entry, _) do
    %{actor: actor, organizations: organizations, invite_token: token} = socket.assigns
    invitation = if is_binary(token), do: Identity.invitation_details(actor, token)

    cond do
      invitation -> assign(socket, invitation: invitation)
      target = entry_path(actor, organizations) -> push_navigate(socket, to: target)
      true -> socket
    end
  end

  defp load(socket, :branches, %{"org" => raw_org}) do
    with {:ok, organization, branches} <- context(socket, raw_org),
         {:ok, setup} <- profile(socket.assigns.actor, organization) do
      socket
      |> assign(
        organization: organization,
        branches: branches,
        entries:
          for(
            branch <- branches,
            path = branch_entry_path(organization, branch.id),
            do: {branch, path}
          ),
        setup: setup
      )
      |> load_setup()
    else
      {:error, reason} -> assign(socket, error: read_error(reason))
    end
  end

  defp profile(actor, %{setup_pending: true, id: org}),
    do: Organizations.owner_setup(actor, org)

  defp profile(_, _), do: {:ok, nil}

  defp load_setup(socket) do
    %{actor: actor, organization: org, branches: branches, params: params, setup: profile} =
      socket.assigns

    cond do
      profile ->
        assign(socket, setup_panel: true)

      !SetupNavigation.visible?(org) ->
        socket

      params["setup"] == "1" or branches == [] ->
        with {:ok, branch} <- setup_branch(branches, params["location"]),
             {:ok, catalog} <- Catalog.setup_catalog(actor, org.id, branch && branch.id),
             {:ok, time} <- setup_time(actor, org, branch) do
          assign(socket,
            setup_panel: true,
            setup_branch: branch,
            setup_catalog: catalog,
            setup_time: time
          )
        else
          {:error, :location} -> assign(socket, error: :location)
          {:error, reason} -> assign(socket, error: read_error(reason))
        end

      true ->
        socket
    end
  end

  defp setup_branch(branches, nil), do: {:ok, List.first(branches)}

  defp setup_branch(branches, raw) do
    with {:ok, id} <- id_param(raw), %{} = branch <- Enum.find(branches, &(&1.id == id)) do
      {:ok, branch}
    else
      _ -> {:error, :location}
    end
  end

  defp setup_time(_, _, nil), do: {:ok, nil}
  defp setup_time(actor, org, branch), do: Scheduling.setup_availability(actor, org.id, branch.id)

  defp profile_fields(:master) do
    [
      {"name", gettext("Имя или название кабинета")},
      {"phone", gettext("Рабочий телефон")},
      {"email", gettext("Контактная почта")}
    ]
  end

  defp profile_fields(:pro) do
    [
      {"name", gettext("Название компании")},
      {"phone", gettext("Рабочий телефон компании")},
      {"email", gettext("Контактная почта компании")}
    ]
  end

  defp read_error(reason) when reason in [:forbidden, :not_found], do: :access
  defp read_error(_), do: :read
end
