defmodule RitmicaWeb.PermanentAddressCard do
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  @impl true
  def update(%{poll: true}, socket) do
    {:ok, socket |> assign(polling: false) |> refresh()}
  end

  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:notice, fn -> nil end)
     |> assign_new(:company_profile, fn -> false end)
     |> refresh()}
  end

  @impl true
  def handle_event("verify-address", _, socket) do
    %{actor: actor, org: org, scope: scope} = socket.assigns

    notice =
      case Ritmica.SiteAddresses.request_permanent_check(actor, org, scope) do
        {:ok, _} -> gettext("Проверка поддомена в очереди.")
        {:error, :rate_limited} -> gettext("Повторить проверку можно через минуту.")
        _ -> gettext("Не удалось запустить проверку.")
      end

    {:noreply, socket |> assign(notice: notice) |> refresh()}
  end

  defp refresh(socket) do
    %{id: id, actor: actor, org: org, scope: scope} = socket.assigns

    summary =
      case Ritmica.SiteAddresses.permanent_summary(actor, org, scope) do
        {:ok, summary} -> summary
        _ -> nil
      end

    socket = assign(socket, summary: summary)

    if summary && summary.state in ~w(available scheduled executing retryable) &&
         !socket.assigns[:polling] && connected?(socket) do
      send_update_after(__MODULE__, [id: id, poll: true], 3_000)
      assign(socket, polling: true)
    else
      socket
    end
  end

  defp address_status(%{address: address, state: state}) do
    cond do
      address.verified_at && is_nil(address.check_reason) -> gettext("Адрес готов")
      state in ~w(available scheduled executing retryable) -> gettext("Подключается")
      address.check_reason -> gettext("Требуется внимание")
      true -> gettext("Подключается")
    end
  end

  defp reason("dns_disabled"), do: gettext("Проверка DNS выключена в этом окружении.")
  defp reason("dns_pending"), do: gettext("Запись DNS ещё не найдена.")
  defp reason("dns_conflict"), do: gettext("Запись DNS указывает на другой сервер.")
  defp reason("tls_invalid"), do: gettext("Сертификат HTTPS для этого имени не прошёл проверку.")
  defp reason("route_pending"), do: gettext("Публичный сервер пока не отвечает.")

  defp reason("route_mismatch"),
    do: gettext("Публичный сервер не подтвердил привязку к этой компании.")

  defp reason(_), do: nil

  defp timestamp(value), do: Calendar.strftime(value, "%d.%m.%Y %H:%M UTC")

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class={["admin-stack", @company_profile && @summary && "work-card admin-card studio-company-address"]} hidden={@company_profile && !@summary}>
      <div :if={@summary} class="admin-stack">
        <h2>{if @summary.local, do: gettext("Онлайн-запись"), else: gettext("Постоянный поддомен")}</h2>
        <p :if={@summary.local} class="work-hint">
          {gettext("Ritmica запущена в режиме разработки. Для онлайн-записи используется локальная ссылка.")}
        </p>
        <p :if={@company_profile && !@summary.local} class="work-hint">
          {gettext("Это основа публичных ссылок компании. Проверка подтверждает подключение поддомена. Доступность записи для клиентов зависит от настроек локации.")}
        </p>
        <div :if={!@summary.local} data-copy-group class="admin-stack">
          <RitmicaWeb.WorkplaceControls.input id={@id <> "-host"} aria-label={gettext("Постоянный поддомен")}
            readonly value={@summary.address.host} />
          <div class="admin-actions">
            <RitmicaWeb.WorkplaceControls.button type="button" variant="outline"
              data-copy-field={@id <> "-host"}>{gettext("Скопировать поддомен")}</RitmicaWeb.WorkplaceControls.button>
          </div>
          <span data-copy-feedback role="status"></span>
        </div>
        <dl class="operator-facts" aria-live="polite">
          <div :if={!@summary.local}><dt>{gettext("Подключение")}</dt><dd>{address_status(@summary)}</dd></div>
          <div :if={@summary.state in ~w(executing available scheduled retryable)}>
            <dt>{gettext("Текущая проверка")}</dt>
            <dd>{if @summary.state == "executing", do: gettext("Проверяем…"), else: gettext("Ожидает запуска")}</dd>
          </div>
          <div :if={@summary.next_at}>
            <dt>{gettext("Следующая попытка")}</dt><dd>{timestamp(@summary.next_at)}</dd>
          </div>
          <div :if={!@summary.local && @summary.address.checked_at}>
            <dt>{gettext("Последняя проверка")}</dt>
            <dd>{timestamp(@summary.address.checked_at)} {reason(@summary.address.check_reason)}</dd>
          </div>
          <div :if={!@summary.local && @summary.address.verified_at && @summary.address.check_reason}>
            <dt>{gettext("Последняя успешная проверка")}</dt><dd>{timestamp(@summary.address.verified_at)}</dd>
          </div>
          <div>
            <dt>{gettext("Публикация")}</dt>
            <dd>{cond do
              @summary.published -> gettext("Опубликовано")
              @summary.booking -> gettext("Черновик")
              true -> gettext("Запись выключена")
            end}</dd>
          </div>
        </dl>
        <div :if={@summary.link} data-copy-group class="admin-stack">
          <RitmicaWeb.WorkplaceControls.input id={@id <> "-url"} aria-label={gettext("Ссылка для записи")}
            readonly value={@summary.link} />
          <div class="admin-actions">
            <RitmicaWeb.WorkplaceControls.action_link href={@summary.link} variant="outline">{gettext("Открыть форму записи")}</RitmicaWeb.WorkplaceControls.action_link>
            <RitmicaWeb.WorkplaceControls.button type="button" variant="outline"
              data-copy-field={@id <> "-url"}>{gettext("Скопировать ссылку")}</RitmicaWeb.WorkplaceControls.button>
          </div>
          <span data-copy-feedback role="status"></span>
        </div>
        <div :if={!@summary.local} class="admin-actions">
          <RitmicaWeb.WorkplaceControls.button type="button" variant="outline"
            phx-click="verify-address" phx-target={@myself}>
            {gettext("Проверить поддомен")}
          </RitmicaWeb.WorkplaceControls.button>
        </div>
        <p :if={@notice} role="status">{@notice}</p>
      </div>
    </section>
    """
  end
end
