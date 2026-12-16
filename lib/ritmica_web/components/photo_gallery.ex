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
  attr(:copy_from, :string, default: nil)

  def gallery(assigns) do
    ~H"""
    <section class="admin-stack">
      <h3>{gettext("Фотографии")}</h3>
      <.live_component module={__MODULE__} id={@id} name={@name} photos={@photos} copy_from={@copy_from} />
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

    {:ok, assign(socket, assigns)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="admin-stack" phx-hook="PhotoGallery" phx-update="ignore" data-photos={Jason.encode!(@photos)}
      data-target={@myself} data-copy-from={@copy_from}
      data-invalid={gettext("Выберите до 12 фотографий PNG, JPEG или WebP, до 500 КБ каждая.")}
      data-unavailable={gettext("Не удалось загрузить фотографии. Попробуйте ещё раз.")}>
      <input type="hidden" name={json_field(@name)} disabled />
      <div class="order-list" data-gallery-list></div>
      <template><div class="order-card photo-gallery-row">
        <RitmicaWeb.OrderGrip.grip label={gettext("Переместить фотографию")} data-photo-grip />
        <SaladUI.Label.label :if={@name == "media"} class="service-toggle"><RitmicaWeb.WorkplaceControls.checkbox name="" data-directions-photo />{gettext("Показать в разделе «Как пройти»")}</SaladUI.Label.label>
        <img alt={gettext("Фотография галереи")} />
        <SaladUI.Button.button type="button" class="work-button work-outline" variant="outline" data-remove-photo>{gettext("Убрать")}</SaladUI.Button.button>
      </div></template>
      <SaladUI.Label.label class="work-button work-outline gallery-upload">
        {gettext("Добавить фотографии")}
        <input type="file" class="work-sr-only" multiple accept="image/png,image/jpeg,image/webp" />
      </SaladUI.Label.label>
      <p data-gallery-error role="alert"></p>
    </div>
    """
  end

  @impl true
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
