defmodule RitmicaWeb.PhotoGallery do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.Catalog.Photo

  @limit 12
  @draft_limit 144
  @draft_key {__MODULE__, :photos}

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:photos, :list, default: [])
  attr(:error, :string, default: nil)
  attr(:context, :map, default: nil)
  attr(:source, :any, default: nil)
  attr(:title, :string, default: nil)
  attr(:share_to, :string, default: nil)
  attr(:copy_from, :string, default: nil)

  def gallery(assigns) do
    ~H"""
    <section class="admin-stack">
      <h3>{@title || gettext("Фотографии")}</h3>
      <.live_component module={__MODULE__} id={@id} name={@name} photos={@photos} context={@context} source={@source} share_to={@share_to} copy_from={@copy_from} />
      <RitmicaWeb.WorkplaceControls.field_error :if={@error}>{@error}</RitmicaWeb.WorkplaceControls.field_error>
    </section>
    """
  end

  @impl true
  def update(assigns, socket) do
    # A gallery reopened after cancellation starts with a new set of draft references.
    unless Map.has_key?(socket.assigns, :name) do
      drafts = Process.get(@draft_key, %{})

      Process.put(
        @draft_key,
        Map.reject(drafts, fn {_ref, entry} -> entry.owner == assigns.id end)
      )
    end

    square = assigns.name in ["gallery", "media"] or String.starts_with?(assigns.name, "works[")
    {:ok, assign(socket, Map.put(assigns, :square, square))}
  end

  @impl true
  def render(assigns) do
    assigns = Map.merge(%{square: false, share_to: nil}, assigns)

    ~H"""
    <div id={@id} class="admin-stack" phx-hook="PhotoGallery" phx-update="ignore" data-photos={Jason.encode!(Enum.map(@photos,&Map.take(&1,~w(id purpose data crop))))}
      data-square={@square} data-share-to={@share_to} data-group={String.slice(@name,6..-2//1)}
      data-target={@myself} data-copy-from={@copy_from}
      data-invalid={if @square,do: gettext("До 12 фото PNG, JPEG или WebP, до 10 МБ каждое."),else: gettext("Выберите до 12 фотографий PNG, JPEG или WebP, до 500 КБ каждая.")}
      data-unavailable={gettext("Не удалось загрузить фотографии. Попробуйте ещё раз.")}>
      <input type="hidden" name={json_field(@name)} disabled />
      <div class="order-list" data-gallery-list></div>
      <template><div class="order-card photo-gallery-row">
        <RitmicaWeb.OrderGrip.grip label={gettext("Переместить фотографию")} data-photo-grip />
        <SaladUI.Label.label :if={@name == "media"} class="service-toggle"><RitmicaWeb.WorkplaceControls.checkbox name="" data-directions-photo />{gettext("Только в разделе «Как пройти»")}</SaladUI.Label.label>
        <RitmicaWeb.WorkplaceControls.button :if={@square} type="button" variant="outline" data-reframe>{gettext("Изменить кадр")}</RitmicaWeb.WorkplaceControls.button>
        <RitmicaWeb.WorkplaceControls.button :if={@share_to} type="button" variant="outline" data-share>{gettext("Добавить в прежнюю подборку локации")}</RitmicaWeb.WorkplaceControls.button>
        <img alt={gettext("Фотография галереи")} />
        <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" data-remove-photo>{gettext("Убрать")}</RitmicaWeb.WorkplaceControls.button>
      </div></template>
      <SaladUI.Label.label class="work-button work-outline gallery-upload">
        {gettext("Добавить фотографии")}
        <input type="file" data-tab-focus class="work-sr-only" multiple accept="image/png,image/jpeg,image/webp" />
      </SaladUI.Label.label>
      <p :if={@name == "media"} class="work-hint">{gettext("Фотографии на странице записи идут в этом порядке. Кадр 1:1, рекомендуем от 1920 × 1920 пикселей. Отмеченные фотографии видны в разделе «Как пройти».")}</p>
      <p :if={@square} class="work-hint">{gettext("До 12 фото PNG, JPEG или WebP, до 10 МБ каждое. Alt + ↑ или ↓ меняет порядок.")}</p>
      <RitmicaWeb.PhotoUpload.crop_dialog :if={@square} id={@id} />
      <p data-gallery-error role="alert"></p>
    </div>
    """
  end

  @impl true
  def handle_event("source", %{"id" => id}, socket) do
    a = socket.assigns

    reply =
      with %{token: token, actor: actor, org: org} <- a.context,
           {:ok, ^actor} <- RitmicaWeb.WorkplaceAuth.current(token, "staff", actor),
           true <- Enum.any?(a.photos, &(&1["id"] == id)),
           {:ok, url} <- original(actor, org, a.source, id),
           true <- is_binary(url) do
        %{data: url}
      else
        _ -> %{}
      end

    {:reply, reply, socket}
  end

  def handle_event(
        "prepare-square",
        %{"data" => url, "crop" => crop, "ticket" => ticket} = params,
        socket
      ) do
    a = socket.assigns

    if a.square and is_binary(url) and byte_size(url) <= 13_333_400 and is_binary(ticket) and
         byte_size(ticket) <= 64 do
      {:noreply,
       socket
       |> assign(ticket: ticket, previous: params["previous"])
       |> start_async(:square, fn ->
         Ritmica.Catalog.Gallery.render_square(url, crop, Ecto.UUID.generate())
       end)}
    else
      {:noreply, push_event(socket, "prepared:" <> a.id, %{ticket: ticket})}
    end
  end

  def handle_event("stage-photo", %{"data" => data, "ref" => ref}, socket) do
    drafts = Process.get(@draft_key, %{})
    name = socket.assigns.name
    owner = socket.assigns.id

    # The gallery and the enclosing form run in the same LiveView process.
    # Retain bytes within that process until save, without including them in form changes.
    case drafts do
      %{^ref => %{owner: ^owner, name: ^name, data: ^data}} ->
        {:reply, %{ref: ref}, socket}

      _ ->
        if map_size(drafts) < @draft_limit and
             Enum.count(drafts, fn {_ref, entry} -> entry.owner == owner end) < @limit and
             Photo.valid_data_url?(data) do
          ref = Ecto.UUID.generate()
          Process.put(@draft_key, Map.put(drafts, ref, %{owner: owner, name: name, data: data}))
          {:reply, %{ref: ref}, socket}
        else
          {:reply, %{}, socket}
        end
    end
  end

  def handle_event("stage-photo", _, socket), do: {:reply, %{}, socket}

  def handle_event("drop-photo", %{"ref" => ref}, socket) do
    drafts = Process.get(@draft_key, %{})

    case drafts do
      %{^ref => %{owner: owner}} when owner == socket.assigns.id ->
        Process.put(@draft_key, Map.delete(drafts, ref))

      _ ->
        :ok
    end

    {:noreply, socket}
  end

  @impl true
  def handle_async(:square, result, socket) do
    a = socket.assigns
    drafts = Process.get(@draft_key, %{})
    reply = %{ticket: a.ticket}

    reply =
      with {:ok, %{} = item} <- result,
           true <- map_size(drafts) < @draft_limit,
           true <- Enum.count(drafts, fn {_, d} -> d.owner == a.id end) <= @limit do
        ref = Ecto.UUID.generate()

        Process.put(
          @draft_key,
          Map.put(drafts, ref, %{owner: a.id, name: a.name, prepared: item, previous: a.previous})
        )

        Map.merge(reply, %{ref: ref, data: item["data"]})
      else
        _ -> reply
      end

    {:noreply, push_event(socket, "prepared:" <> a.id, reply)}
  end

  defp original(actor, org, {:service, scope, service}, id),
    do: Ritmica.Catalog.gallery_original(actor, org, scope, service, id)

  defp original(actor, org, {:works, branch, group}, id) do
    with {:ok, %{can_edit_works: true, works: groups}} <-
           Ritmica.Organizations.get_branch(actor, org, branch, :branch_settings),
         %{} = item <- Enum.find(groups[group] || [], &(&1["id"] == id)),
         do: {:ok, item["original"]}
  end

  defp original(actor, org, {:branch, branch}, id) do
    with {:ok, %{media: photos}} <-
           Ritmica.Organizations.get_branch(actor, org, branch, :branch_settings),
         %{} = item <- Enum.find(photos || [], &(&1["id"] == id)),
         do: {:ok, branch_photo_original(item)}
  end

  defp original(_, _, _, _), do: {:error, :not_found}

  defp branch_photo_original(%{"original" => url}) when byte_size(url) <= 13_333_400, do: url
  defp branch_photo_original(item), do: item["data"]

  def decode_works(%{"works" => groups} = params) when is_map(groups) do
    edits =
      for {key, _} <- groups, String.ends_with?(key, "_json"), into: %{} do
        group = String.replace_suffix(key, "_json", "")
        {group, decode(groups, group, "works[#{group}]")[group]}
      end

    Map.put(params, "works", edits)
  end

  def decode_works(params), do: params

  def decode(params, name, full_name \\ nil) do
    case Map.pop(params, name <> "_json") do
      {nil, params} ->
        params

      {json, params} ->
        with true <- is_binary(json),
             {:ok, photos} when is_list(photos) and length(photos) <= @limit <- Jason.decode(json),
             {:ok, photos} <- resolve_drafts(photos, full_name || name) do
          Map.put(params, name, photos)
        else
          _ -> Map.put(params, name, :invalid)
        end
    end
  end

  defp resolve_drafts(photos, name) do
    drafts = Process.get(@draft_key, %{})

    Enum.reduce_while(photos, {:ok, []}, fn
      %{"ref" => ref} = photo, {:ok, acc} ->
        case drafts do
          %{^ref => %{name: ^name, prepared: item, previous: previous}} ->
            prepared = %{prepared: item, previous: previous, purpose: photo["purpose"]}
            {:cont, {:ok, [prepared | acc]}}

          %{^ref => %{name: ^name, data: data}} ->
            {:cont, {:ok, [Map.put(Map.delete(photo, "ref"), "data", data) | acc]}}

          _ ->
            {:halt, :invalid}
        end

      photo, {:ok, acc} ->
        {:cont, {:ok, [photo | acc]}}
    end)
    |> case do
      {:ok, photos} -> {:ok, Enum.reverse(photos)}
      :invalid -> :invalid
    end
  end

  # Append the suffix to the leaf while keeping the parent form keys intact.
  defp json_field(name) do
    if String.ends_with?(name, "]"),
      do: String.trim_trailing(name, "]") <> "_json]",
      else: name <> "_json"
  end
end
