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
    <div id={@id} phx-hook="AddressField">
      <AdminFields.field name={@name} label={gettext("Адрес")} value={@value} maxlength="255" error={@error} />
      <SaladUI.Button.button :if={@configured} type="button" class="work-button work-outline" phx-click="suggest" phx-target={@myself}>{gettext("Найти адрес")}</SaladUI.Button.button>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <ul :if={@choices != []}>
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

  defp allowed(actor, nil), do: Access.operator(actor)

  defp allowed(actor, org) do
    with {:ok, _} <- Access.authorize(actor, org, :manage), do: :ok
  end
end
