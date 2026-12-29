defmodule RitmicaWeb.OperatorIntegrationFields do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  import RitmicaWeb.AdminFields, only: [field: 1]

  attr(:states, :map, required: true)
  attr(:params, :map, required: true)
  attr(:actor, :integer, required: true)
  attr(:token, :string, required: true)
  attr(:notice, :string, default: nil)
  attr(:undo, :map, default: nil)
  attr(:toast_sequence, :integer, required: true)
  attr(:toast_kind, :string, required: true)

  def integrations(assigns) do
    assigns =
      assign(assigns,
        providers: [
          {"regru", "Рег.ру", "regru.png", gettext("Управление DNS для сайтов и онлайн-записи.")},
          {"dadata", "DaData", "dadata.svg",
           gettext("Подсказки адресов и определение часового пояса.")}
        ]
      )

    ~H"""
    <section class="operator-card-grid">
      <SaladUI.Card.card :for={{provider, title, logo, description} <- @providers}
        class="work-card admin-card operator-directory-card" aria-label={title} id={"provider-" <> provider}>
        <img class="operator-integration-logo" src={"/work-assets/brand/integrations/" <> logo} alt={title} />
        <p>{description}</p>
        <.status_badge state={@states[provider]} />
        <p :if={@states[provider] && @states[provider].checked_at} class="work-hint">
          {gettext("Последняя проверка")} · {checked_at(@states[provider])}
        </p>
        <p :if={provider == "regru"}>{dns_mode()}</p>
        <RitmicaWeb.WorkplaceControls.action_link id={"configure-" <> provider} patch={path(provider, "status")}
          variant="outline" aria-label={gettext("Открыть %{provider}", provider: title)} aria-haspopup="dialog">
          {gettext("Открыть")}
        </RitmicaWeb.WorkplaceControls.action_link>
      </SaladUI.Card.card>
    </section>
    <%= for {provider, title, _logo, description} <- @providers, @params["configure"] == provider do %>
      <RitmicaWeb.EntityDrawer.drawer id={"integration-drawer-" <> provider} trigger={"configure-" <> provider}
        actor={@actor} token={@token} target={nil} title={title} caption={gettext("Интеграция")}
        close="/admin/integrations" tab={tab(@params)}
        tabs={[{"status", gettext("Состояние")}, {"settings", gettext("Настройки")}]}
        path={fn tab -> path(provider, tab) end}>
        <:summary>
          <.status_badge state={@states[provider]} />
        </:summary>
        <RitmicaWeb.WorkplaceControls.toast :if={@notice || @undo} id={"integration-toast-#{@toast_sequence}"}
          kind={if @notice, do: @toast_kind, else: "success"}>
          {@notice || gettext("Сохранено.")}
          <:action :if={@undo}>
            <RitmicaWeb.WorkplaceControls.button type="button" phx-click="undo-integration"
              phx-value-event={@undo.event} variant="outline">{gettext("Отменить сохранение")}</RitmicaWeb.WorkplaceControls.button>
          </:action>
        </RitmicaWeb.WorkplaceControls.toast>
        <.connection_status :if={tab(@params) == "status"} provider={provider} description={description}
          state={@states[provider]} />
        <.settings :if={tab(@params) == "settings"} provider={provider} configured={Map.has_key?(@states, provider)} />
      </RitmicaWeb.EntityDrawer.drawer>
    <% end %>
    """
  end

  attr(:provider, :string, required: true)
  attr(:description, :string, required: true)
  attr(:state, :map, default: nil)

  defp connection_status(assigns) do
    ~H"""
    <div class="admin-stack">
      <SaladUI.Card.card class="work-card admin-card admin-stack">
        <h3>{gettext("Подключение")}</h3>
        <p class="work-hint">{@description}</p>
        <div class="admin-row">
          <span>{gettext("Учётные данные")}</span>
          <strong>{if @state, do: gettext("Сохранены"), else: gettext("Не заданы")}</strong>
        </div>
        <div class="admin-row">
          <span>{gettext("Последняя проверка")}</span>
          <strong>{checked_at(@state)}</strong>
        </div>
        <div :if={@state && @state.checked_at} class="admin-stack">
          <.status_badge state={@state} />
          <p>{check_message(@provider, check_result(@state.check_status))}</p>
        </div>
        <p :if={@state && !@state.checked_at} class="work-hint">{gettext("Проверьте подключение с сохранёнными учётными данными.")}</p>
        <p :if={!@state} class="work-hint">{gettext("Укажите учётные данные в настройках, чтобы проверить подключение.")}</p>
        <RitmicaWeb.WorkplaceControls.button :if={@state} type="button" phx-click="check-integration"
          phx-value-provider={@provider} phx-disable-with={gettext("Проверяем…")} variant="primary">
          {gettext("Проверить подключение")}
        </RitmicaWeb.WorkplaceControls.button>
        <RitmicaWeb.WorkplaceControls.action_link :if={!@state} patch={path(@provider, "settings")} variant="primary">{gettext("Перейти в настройки")}</RitmicaWeb.WorkplaceControls.action_link>
      </SaladUI.Card.card>
      <SaladUI.Card.card :if={@provider == "regru"} class="work-card admin-card admin-stack">
        <h3>{gettext("Настройка DNS")}</h3>
        <p>{dns_mode()}</p>
      </SaladUI.Card.card>
    </div>
    """
  end

  attr(:provider, :string, required: true)
  attr(:configured, :boolean, required: true)

  defp settings(assigns) do
    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack">
      <h3>{gettext("Учётные данные")}</h3>
      <p class="work-hint">{if @configured,
        do: gettext("Учётные данные сохранены и скрыты. Заполните все поля, чтобы заменить их."),
        else: gettext("Введите учётные данные для подключения.")}</p>
      <form id={"integration-" <> @provider} phx-submit="integration" class="admin-stack" phx-hook="IntegrationCredentials">
        <input type="hidden" name="provider" value={@provider} />
        <.field :if={@provider == "regru"} name="username" label={gettext("Логин REG.RU")} required autocomplete="off" />
        <.field :if={@provider == "regru"} name="password" label={gettext("Пароль API REG.RU")} type="password" required autocomplete="new-password" />
        <.field :if={@provider == "dadata"} name="token" label={gettext("API-ключ DaData")} type="password" required autocomplete="new-password" />
        <div class="work-confirm-actions">
          <RitmicaWeb.WorkplaceControls.button type="submit" variant="primary">{gettext("Сохранить")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button type="submit" name="intent" value="check"
            variant="outline" phx-disable-with={gettext("Проверяем…")}>
            {gettext("Проверить введённые данные")}
          </RitmicaWeb.WorkplaceControls.button>
        </div>
      </form>
      <p class="work-hint">{gettext("Проверка введённых данных не изменяет текущие настройки и состояние подключения.")}</p>
    </SaladUI.Card.card>
    """
  end

  attr(:state, :map, default: nil)

  defp status_badge(assigns) do
    {label, status} =
      case assigns.state do
        nil -> {gettext("Не настроено"), "integration-unconfigured"}
        %{check_status: nil} -> {gettext("Не проверено"), "integration-unchecked"}
        %{check_status: :ok} -> {gettext("Работает"), "integration-connected"}
        _ -> {gettext("Ошибка подключения"), "integration-error"}
      end

    assigns = assign(assigns, label: label, status: status)

    ~H"""
    <span class="work-badge" data-status={@status}>{@label}</span>
    """
  end

  def tab(%{"tab" => "status"}), do: "status"
  def tab(_), do: "settings"

  defp path(provider, tab),
    do: "/admin/integrations?" <> URI.encode_query(%{configure: provider, tab: tab})

  defp checked_at(%{checked_at: %DateTime{} = time}),
    do: RitmicaWeb.Values.local(time, "Europe/Moscow", "%d.%m.%Y %H:%M:%S") <> " МСК"

  defp checked_at(_), do: gettext("Ещё не проводилась")

  defp check_result(:ok), do: :ok
  defp check_result(reason), do: {:error, reason}

  defp dns_mode do
    if Ritmica.SiteAddresses.Host.dns_mode() == :automatic,
      do: gettext("Автоматическая настройка DNS включена."),
      else: gettext("Локальный режим. Поддомены резервируются только в базе Ritmica.")
  end

  def check_message(_, :ok), do: gettext("Подключение работает.")

  def check_message(_, {:error, :credentials_unavailable}),
    do: gettext("Учётные данные недоступны. Укажите их в настройках.")

  def check_message(_, {:error, :invalid_settings}),
    do: gettext("Заполните все поля для проверки подключения.")

  def check_message(_, {:error, :stale_settings}),
    do: gettext("Учётные данные изменились во время проверки. Повторите проверку.")

  def check_message(_, {:error, :forbidden}),
    do: gettext("Нет доступа к проверке подключения.")

  def check_message("regru", {:error, :ip_denied}),
    do: gettext("Рег.ру запрещает доступ с IP-адреса сервера.")

  def check_message("regru", {:error, :rejected}),
    do: gettext("Рег.ру отклонил запрос. Проверьте логин, пароль API и настройки доступа.")

  def check_message("dadata", {:error, :rejected}),
    do:
      gettext(
        "DaData отклонила запрос. Проверьте API-ключ, подтверждение почты и лимит подсказок."
      )

  def check_message(_, {:error, _}),
    do: gettext("Сервис временно недоступен. Повторите проверку позже.")
end
