defmodule RitmicaWeb.AddressField do
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent
  alias Ritmica.{Access, PlatformIntegrations, Workplace}
  alias RitmicaWeb.AdminFields

  @impl true
  def update(attrs, socket) do
    socket =
      if socket.assigns[:value] != attrs.value,
        do: assign(socket, choices: [], notice: nil),
        else: socket

    {:ok,
     socket
     |> assign(attrs)
     |> assign_new(:choices, fn -> [] end)
     |> assign_new(:notice, fn -> nil end)
     |> assign_new(:configured, fn -> PlatformIntegrations.configured?("dadata") end)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} phx-hook="AddressField" data-pending={gettext("Определяем часовой пояс…")} data-manual={gettext("Уточните часовой пояс вручную.")} data-map-pending={gettext("Готовим снимок карты…")}>
      <AdminFields.field name={@name} label={gettext("Адрес")} value={@value} maxlength="255" error={@error} />
      <SaladUI.Button.button :if={@configured} type="button" class="work-button work-outline" phx-click="suggest" phx-target={@myself}>{gettext("Найти адрес")}</SaladUI.Button.button>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <div :if={assigns[:map_enabled]} id={@id <> "-point"} phx-update="ignore" class="admin-stack" data-point data-saved-preview={preview_key(assigns[:saved_preview_point])}>
        <input type="hidden" name="map_point[address]" value={@point["address"] || @value} />
        <input type="hidden" name="map_point[source]" value={@point["source"] || "manual"} />
        <input type="hidden" name="map_preview" data-map-preview-input />
        <AdminFields.field name="map_point[lat]" label={gettext("Широта")} value={@point["lat"]} type="number" step="any" min="-85.051129" max="85.051129" />
        <AdminFields.field name="map_point[lon]" label={gettext("Долгота")} value={@point["lon"]} type="number" step="any" min="-180" max="180" />
        <SaladUI.Button.button type="button" class="work-button work-outline" data-preview-point>{gettext("Проверить на карте")}</SaladUI.Button.button>
        <div data-map-preview></div>
        <p data-point-status role="status" class="work-hint"></p>
        <p data-map-preview-status role="status" class="work-hint"></p>
        <SaladUI.Label.label class="service-toggle"><RitmicaWeb.WorkplaceControls.checkbox name="map_point[confirmed]" checked={@point["confirmed"] == true} />{gettext("Подтверждаю точку на карте")}</SaladUI.Label.label>
      </div>
      <span data-zone-status role="status" class="work-hint" phx-update="ignore" id={@id <> "-zone-status"}></span>
      <ul :if={@choices != []} data-query={@value}>
        <li :for={address <- @choices}><SaladUI.Button.button type="button" class="work-button work-outline" data-address-choice={address}>{address}</SaladUI.Button.button></li>
      </ul>
    </div>
    """
  end

  @impl true
  def handle_event("suggest", _, socket) do
    a = socket.assigns

    with {:ok, %{account_id: actor}} <- Workplace.authenticate(a.token, a.purpose),
         :ok <- allowed(actor, a.org),
         {:ok, rows} when is_list(rows) <- PlatformIntegrations.suggest(a.value || "") do
      {:noreply,
       assign(socket,
         choices: rows,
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

  def handle_event("resolve-zone", %{"address" => selected}, socket) do
    a = socket.assigns

    result =
      with {:ok, %{account_id: actor}} <- Workplace.authenticate(a.token, a.purpose),
           {:ok, details} <- PlatformIntegrations.address_details(actor, a.org, selected),
           do: details

    {:reply, if(is_map(result), do: result, else: %{}), socket}
  end

  defp allowed(actor, nil), do: Access.operator(actor)

  defp allowed(actor, org) do
    with {:ok, _} <- Access.authorize(actor, org, :manage), do: :ok
  end

  defp preview_key(%{"lat" => lat, "lon" => lon, "address" => address, "confirmed" => true}),
    do: Jason.encode!([lat, lon, address])

  defp preview_key(_), do: nil
end
