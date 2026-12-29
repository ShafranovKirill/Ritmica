defmodule RitmicaWeb.AddressField do
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  alias Ritmica.{Access, PlatformIntegrations, Workplace}
  alias RitmicaWeb.AdminFields

  @impl true
  def update(attrs, socket) do
    socket =
      if attrs[:map_enabled] != true and socket.assigns[:value] != attrs.value,
        do: assign(socket, choices: [], notice: nil),
        else: socket

    {:ok,
     socket
     |> assign(attrs)
     |> assign_new(:map_enabled, fn -> false end)
     |> assign_new(:choices, fn -> [] end)
     |> assign_new(:query, fn -> nil end)
     |> assign_new(:notice, fn -> nil end)
     |> assign_new(:configured, fn -> PlatformIntegrations.configured?("dadata") end)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} phx-hook="AddressField" class="admin-stack" data-pending={gettext("Определяем часовой пояс…")} data-manual={gettext("Уточните часовой пояс вручную.")} data-map-pending={gettext("Готовим снимок карты…")}
      data-point-pending={gettext("Ищем координаты…")} data-point-ready={gettext("Проверьте положение метки и подтвердите точку.")}
      data-point-imprecise={gettext("Координаты приблизительные. Проверьте положение метки.")}
      data-point-unavailable={gettext("Координаты недоступны. Вы можете указать их вручную.")}
      data-point-coords={gettext("Укажите широту и долготу.")} data-point-edit={gettext("Текст адреса изменился. Подтвердите точку ещё раз.")} data-point-address={gettext("Укажите текст адреса, чтобы добавить метку.")}>
      <AdminFields.field name={@name} label={if @map_enabled, do: gettext("Адрес для клиентов"), else: gettext("Адрес")}
        value={@value} maxlength="255" error={@error} data-client-address />
      <p :if={@map_enabled} class="work-hint">{gettext("Введите адрес так, как хотите показать его на странице записи.")}</p>
      <RitmicaWeb.WorkplaceControls.button :if={@configured && !@map_enabled} type="button" variant="outline" phx-click="suggest" phx-target={@myself}>{gettext("Найти адрес")}</RitmicaWeb.WorkplaceControls.button>
      <div :if={@configured && @map_enabled} id={@id <> "-map-search"} phx-update="ignore" class="admin-stack">
        <SaladUI.Label.label class="work-field">
          <span>{gettext("Найти точку на карте")}</span>
          <AdminFields.search_input data-map-query maxlength="255" placeholder={gettext("Улица и номер дома")} />
        </SaladUI.Label.label>
        <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" data-map-search>{gettext("Найти адрес")}</RitmicaWeb.WorkplaceControls.button>
      </div>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <ul :if={@choices != []} data-query={@query}>
        <li :for={address <- @choices}><RitmicaWeb.WorkplaceControls.button type="button" variant="outline" data-address-choice={address}>{address}</RitmicaWeb.WorkplaceControls.button></li>
      </ul>
      <div :if={@map_enabled} id={@id <> "-point"} phx-update="ignore" class="admin-stack" data-point data-saved-preview={preview_key(assigns[:saved_preview_point])}>
        <input type="hidden" name="map_point[address]" value={@point["address"] || @value} />
        <input type="hidden" name="map_point[source]" value={@point["source"] || "manual"} />
        <input type="hidden" name="map_preview" data-map-preview-input />
        <div class="branch-contact-grid">
          <AdminFields.field name="map_point[lat]" label={gettext("Широта")} value={@point["lat"]} type="number" step="any" min="-85.051129" max="85.051129" />
          <AdminFields.field name="map_point[lon]" label={gettext("Долгота")} value={@point["lon"]} type="number" step="any" min="-180" max="180" />
        </div>
        <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" data-preview-point>{gettext("Проверить на карте")}</RitmicaWeb.WorkplaceControls.button>
        <div data-map-preview></div>
        <p data-point-status role="status" class="work-hint"></p>
        <p data-map-preview-status role="status" class="work-hint"></p>
        <SaladUI.Label.label class="service-toggle"><RitmicaWeb.WorkplaceControls.checkbox name="map_point[confirmed]" checked={@point["confirmed"] in [true, "true", "on"]} />{gettext("Подтверждаю точку на карте")}</SaladUI.Label.label>
        <p class="work-hint">{gettext("Чтобы оставить только текст адреса, снимите флажок и сохраните.")}</p>
      </div>
      <span data-zone-status role="status" class="work-hint" phx-update="ignore" id={@id <> "-zone-status"}></span>
    </div>
    """
  end

  @impl true
  def handle_event("suggest", %{"map_query" => query}, %{assigns: %{map_enabled: true}} = socket)
      when is_binary(query) and byte_size(query) <= 1020,
      do: search(String.trim(query), socket)

  def handle_event("suggest", _, socket), do: search(socket.assigns.value || "", socket)

  def handle_event("resolve-zone", %{"address" => selected}, socket) do
    a = socket.assigns

    result =
      with {:ok, %{account_id: actor}} <- Workplace.authenticate(a.token, a.purpose),
           {:ok, details} <- PlatformIntegrations.address_details(actor, a.org, selected),
           do: details

    {:reply, if(is_map(result), do: result, else: %{}), socket}
  end

  defp search(query, socket) do
    a = socket.assigns

    with {:ok, %{account_id: actor}} <- Workplace.authenticate(a.token, a.purpose),
         :ok <- allowed(actor, a.org),
         {:ok, rows} when is_list(rows) <- PlatformIntegrations.suggest(query) do
      {:noreply,
       assign(socket,
         choices: rows,
         query: query,
         notice: if(rows == [], do: gettext("Адрес не найден. Уточните запрос."))
       )}
    else
      _ ->
        {:noreply,
         assign(socket,
           choices: [],
           notice: gettext("Подсказки недоступны. Введите адрес вручную.")
         )}
    end
  end

  defp allowed(actor, nil), do: Access.operator(actor)

  defp allowed(actor, org) do
    with {:ok, _} <- Access.authorize(actor, org, :manage), do: :ok
  end

  defp preview_key(%{"lat" => lat, "lon" => lon, "address" => address, "confirmed" => true}),
    do: Jason.encode!([lat, lon, address])

  defp preview_key(_), do: nil
end
