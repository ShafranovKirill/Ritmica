defmodule RitmicaWeb.StaffProfileLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  alias Ritmica.{Catalog, Organizations, Workplace}

  @tabs ~w(info services online extra settings)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:profile, nil)
     |> assign(:error, nil)
     |> assign(:notice, nil)
     |> allow_upload(:photo,
       accept: ~w(.png .jpg .jpeg .webp),
       max_entries: 1,
       max_file_size: 512_000
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:tab, if(params["tab"] in @tabs, do: params["tab"], else: "info"))
     |> load(params)}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    if authenticated?(socket) do
      {:noreply, load(socket, socket.assigns.params)}
    else
      {:noreply, redirect(socket, to: "/admin/sign-in")}
    end
  end

  @impl true
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event(
        "save",
        %{"performer" => submitted},
        %{assigns: %{profile: %{id: _}, org: %{role: :owner}, tab: tab}} = socket
      )
      when tab in ["info", "settings"] do
    %{org: org, profile: profile, actor: actor} = socket.assigns

    if authenticated?(socket) do
      attrs =
        Map.take(
          submitted,
          if(tab == "info",
            do: ["name", "specialization", "position", "public_description"],
            else: ["dismissed", "archived"]
          )
        )

      photo =
        if tab == "info" do
          consume_uploaded_entries(socket, :photo, fn %{path: path}, _entry ->
            {:ok, photo_data(path)}
          end)
          |> List.first()
        end

      attrs = if is_binary(photo), do: Map.put(attrs, "photo_data", photo), else: attrs

      if photo == :invalid do
        {:noreply, assign(socket, error: gettext("Файл фотографии повреждён"), notice: nil)}
      else
        case Catalog.update_performer(actor, org.id, profile.id, attrs) do
          {:ok, _} ->
            {:noreply,
             socket
             |> load(socket.assigns.params)
             |> assign(notice: gettext("Данные сотрудника сохранены"), error: nil)}

          {:error, %Ecto.Changeset{} = changeset} ->
            message =
              changeset.errors
              |> Enum.map_join(", ", fn {field, {text, _}} -> "#{field}: #{text}" end)

            {:noreply, assign(socket, error: message, notice: nil)}

          _ ->
            {:noreply,
             assign(socket, error: gettext("Не удалось сохранить данные сотрудника"), notice: nil)}
        end
      end
    else
      {:noreply, redirect(socket, to: "/admin/sign-in")}
    end
  end

  def handle_event("save", _, socket) do
    {:noreply, assign(socket, error: gettext("Изменение сотрудника недоступно"))}
  end

  defp authenticated?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "staff"))
  end

  defp photo_data(path) do
    with {:ok, bytes} <- File.read(path),
         true <- byte_size(bytes) <= 512_000,
         mime when not is_nil(mime) <- image_mime(bytes) do
      "data:#{mime};base64,#{Base.encode64(bytes)}"
    else
      _ -> :invalid
    end
  end

  defp image_mime(<<137, 80, 78, 71, 13, 10, 26, 10, _::binary>>), do: "image/png"
  defp image_mime(<<255, 216, 255, _::binary>>), do: "image/jpeg"
  defp image_mime(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: "image/webp"
  defp image_mime(_), do: nil

  defp load(
         socket,
         %{"org" => raw_org, "branch" => raw_branch, "performer" => raw_performer} = params
       ) do
    actor = socket.assigns.actor

    with {org_id, ""} <- Integer.parse(raw_org),
         {branch_id, ""} <- Integer.parse(raw_branch),
         {performer_id, ""} <- Integer.parse(raw_performer),
         {:ok, orgs} <- Organizations.list_for_account(actor),
         %{role: role} = org when role in [:owner, :admin] <- Enum.find(orgs, &(&1.id == org_id)),
         {:ok, branches} <- Organizations.list_branches(actor, org_id),
         %{id: ^branch_id} = branch <- Enum.find(branches, &(&1.id == branch_id)),
         {:ok, performers} <- Catalog.branch_performers(actor, org_id, branch_id),
         %{id: ^performer_id} = profile <- Enum.find(performers, &(&1.id == performer_id)),
         {:ok, photo_data} <- Catalog.performer_photo(actor, org_id, branch_id, performer_id),
         {:ok, offerings} <- Catalog.list_offerings(actor, org_id, branch_id),
         {:ok, services} <- Catalog.branch_services(actor, org_id, branch_id) do
      assign(socket,
        params: params,
        org: org,
        branches: branches,
        branch: branch,
        performers: performers,
        profile: %{profile | photo_data: photo_data},
        offerings: Enum.filter(offerings, &(&1.performer_id == performer_id)),
        services: Map.new(services, &{&1.id, &1}),
        error: nil
      )
    else
      _ ->
        assign(socket,
          params: params,
          profile: nil,
          org: nil,
          branch: nil,
          branches: [],
          performers: [],
          offerings: [],
          services: %{},
          notice: nil,
          error: gettext("Сотрудник недоступен")
        )
    end
  end

  defp path(assigns, tab) do
    base =
      "/admin/organizations/#{assigns.org.id}/branches/#{assigns.branch.id}/staff/#{assigns.profile.id}"

    if tab == "info", do: base, else: base <> "?tab=" <> tab
  end

  defp photo_error(:too_large), do: gettext("Файл больше 512 КБ.")
  defp photo_error(:not_accepted), do: gettext("Выберите изображение PNG, JPG или WebP.")
  defp photo_error(:too_many_files), do: gettext("Выберите одну фотографию.")
  defp photo_error(_), do: gettext("Не удалось загрузить фото. Выберите файл ещё раз.")

  defp initials(name) do
    name |> String.split(~r/\s+/, trim: true) |> Enum.take(2) |> Enum.map_join(&String.first/1)
  end
end
