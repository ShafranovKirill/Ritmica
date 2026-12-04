defmodule RitmicaWeb.OperatorLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  alias Ritmica.{Organizations, Publication, SiteAddresses, Workplace}
  alias Ritmica.Organizations.{Onboarding, Organization}

  @fields [
    {"name", "Рабочее название"},
    {"branch_name", "Первый филиал"},
    {"time_zone", "Часовой пояс"},
    {"branch_address", "Адрес филиала"},
    {"contact_name", "Контакт по подключению"},
    {"phone", "Служебный телефон"},
    {"email", "Служебная почта"},
    {"owner_name", "Имя владельца"},
    {"owner_email", "Рабочая почта владельца"}
  ]

  @impl true
  def mount(_, _, socket) do
    {:ok,
     assign(socket,
       data: nil,
       params: %{},
       notice: nil,
       fields: @fields,
       blocks: Enum.map(Organization.block_keys(), &Atom.to_string/1),
       finish_key: Workplace.random_token()
     )}
  end

  @impl true
  def handle_params(params, _, socket),
    do: {:noreply, socket |> assign(params: params, notice: nil) |> refresh()}

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event(event, params, socket) do
    if authorized?(socket), do: command(event, params, socket), else: {:noreply, refresh(socket)}
  end

  defp command("start", _, %{assigns: %{live_action: :organizations, actor: actor}} = socket) do
    case Onboarding.start(actor) do
      {:ok, draft} -> {:noreply, push_navigate(socket, to: "/operator/drafts/#{draft.id}")}
      error -> outcome(socket, error)
    end
  end

  defp command(
         "save",
         %{"revision" => revision} = params,
         %{assigns: %{live_action: :draft, actor: actor, data: %{draft: %{id: id} = draft}}} =
           socket
       ) do
    values =
      Map.take(params, Enum.map(@fields, &elem(&1, 0)))
      |> Map.put("blocks", Map.get(params, "blocks", []))

    step = if params["next"], do: min(4, draft.step + 1), else: draft.step

    with {:ok, revision} <- id_param(revision) do
      outcome(socket, Onboarding.save(actor, id, revision, step, values))
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "finish",
         %{"revision" => revision, "key" => key},
         %{assigns: %{live_action: :draft, actor: actor, data: %{draft: %{id: id}}}} = socket
       ) do
    with {:ok, revision} <- id_param(revision),
         {:ok, result} <- Onboarding.finish(actor, id, revision, key) do
      {:noreply, socket |> refresh() |> assign(notice: "Кабинет создан.", created: result)}
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "claim",
         %{"kind" => kind, "host" => host},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       )
       when kind in ["subdomain", "custom"] do
    kind = if kind == "subdomain", do: :subdomain, else: :custom
    outcome(socket, SiteAddresses.claim(actor, org, kind, host))
  end

  defp command(
         event,
         %{"id" => id},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       )
       when event in ["verify", "primary"] do
    with {:ok, id} <- id_param(id) do
      result =
        if event == "verify",
          do: SiteAddresses.verify(actor, org, id),
          else: SiteAddresses.set_primary(actor, org, id)

      outcome(socket, result)
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "ready",
         %{"revision" => revision, "reason" => reason},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       ) do
    with {:ok, revision} <- id_param(revision) do
      outcome(socket, Publication.mark_ready(actor, org, revision, reason))
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "publish",
         %{"revision" => revision, "key" => key},
         %{assigns: %{live_action: :site, actor: actor, data: %{org: org}}} = socket
       ) do
    with {:ok, revision} <- id_param(revision),
         {:ok, release} <- Publication.publish(actor, org, revision, key) do
      {:noreply, socket |> refresh() |> assign(notice: "Версия опубликована.", release: release)}
    else
      error -> outcome(socket, error)
    end
  end

  defp command(_, _, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    if authorized?(socket) do
      case load(socket.assigns.actor, socket.assigns.live_action, socket.assigns.params) do
        {:ok, data} -> assign(socket, data: data)
        _ -> assign(socket, data: nil, notice: "Объект недоступен.")
      end
    else
      socket |> assign(data: nil) |> redirect(to: "/operator/sign-in")
    end
  end

  defp authorized?(socket) do
    %{actor: actor, work_token: token} = socket.assigns
    match?({:ok, %{account_id: ^actor}}, Workplace.authenticate(token, "operator"))
  end

  defp load(actor, :organizations, _) do
    with {:ok, orgs} <- Organizations.list_for_operator(actor),
         {:ok, drafts} <- Onboarding.active(actor),
         do: {:ok, %{orgs: orgs, drafts: drafts}}
  end

  defp load(actor, :draft, %{"id" => id}) do
    with {:ok, id} <- id_param(id),
         {:ok, draft} <- Onboarding.get(actor, id),
         do: {:ok, %{draft: draft}}
  end

  defp load(actor, :site, %{"id" => id}) do
    with {:ok, id} <- id_param(id),
         {:ok, %{name: name}} <- Organizations.get_for_operator(actor, id),
         {:ok, addresses} <- SiteAddresses.list(actor, id) do
      page =
        case Publication.preview(actor, id) do
          {:ok, page} -> page
          _ -> nil
        end

      {:ok, %{org: id, name: name, addresses: addresses, page: page}}
    else
      _ -> {:error, :not_found}
    end
  end

  defp outcome(socket, {:ok, _}),
    do: {:noreply, socket |> refresh() |> assign(notice: "Сохранено.")}

  defp outcome(socket, {:error, reason}),
    do: {:noreply, assign(socket, notice: error_text(reason))}

  defp error_text({:stale, _}), do: "Данные изменились. Откройте актуальную версию."
  defp error_text(:address_not_ready), do: "Адрес ещё не готов."
  defp error_text(:address_unavailable), do: "Адрес недоступен."
  defp error_text(:verification_unavailable), do: "Проверка адреса временно недоступна."
  defp error_text(:publication_not_ready), do: "Эта ревизия ещё не согласована."
  defp error_text(_), do: "Проверьте данные операции."

  defp id_param(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_input}
    end
  end

  defp id_param(_), do: {:error, :invalid_input}

  @impl true
  def render(assigns) do
    ~H"""
    <header>
      <.link navigate="/operator">Подключения Ritmica</.link>
      <form method="post" action="/operator/sign-out">
        <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
        <button>Выйти</button>
      </form>
    </header>
    <main>
      <p :if={@notice} role="status">{@notice}</p>

      <section :if={@live_action == :organizations && @data}>
        <h1>Подключения</h1>
        <button phx-click="start">Подключить организацию</button>
        <ul><li :for={org <- @data.orgs}>
          {org.name}
          <.link :if={:online_booking in org.enabled_blocks} navigate={"/operator/organizations/#{org.id}/site"}>Сайт</.link>
        </li></ul>
        <h2 :if={@data.drafts != []}>Черновики</h2>
        <ul><li :for={draft <- @data.drafts}>
          <.link navigate={"/operator/drafts/#{draft.id}"}>{draft.name || "Новая организация"}</.link>
        </li></ul>
      </section>

      <section :if={@live_action == :draft && @data}>
        <h1>Подключить организацию</h1>
        <form :if={!@data.draft.organization_id} id="onboarding-form" phx-submit="save">
          <input type="hidden" name="revision" value={@data.draft.revision} />
          <label :for={{field, label} <- @fields}>
            {label} <input name={field} value={@data.draft.data[field]} />
          </label>
          <fieldset>
            <legend>Блоки</legend>
            <label :for={block <- @blocks}>
              <input type="checkbox" name="blocks[]" value={block} checked={block in (@data.draft.data["blocks"] || [])} />
              {block}
            </label>
          </fieldset>
          <button>Сохранить черновик</button>
          <button :if={@data.draft.step < 4} name="next" value="true">Сохранить и продолжить</button>
        </form>
        <form :if={!@data.draft.organization_id && @data.draft.step == 4} id="onboarding-finish" phx-submit="finish">
          <input type="hidden" name="revision" value={@data.draft.revision} />
          <input type="hidden" name="key" value={@finish_key} />
          <button>Создать кабинет</button>
        </form>
        <.link :if={@data.draft.organization_id && "online_booking" in (@data.draft.data["blocks"] || [])}
          navigate={"/operator/organizations/#{@data.draft.organization_id}/site"}>Перейти к адресу сайта</.link>
      </section>

      <section :if={@live_action == :site && @data}>
        <h1>Сайт · {@data.name}</h1>
        <form id="site-claim" phx-submit="claim">
          <label>Тип адреса <select name="kind"><option value="subdomain">Поддомен</option><option value="custom">Свой домен</option></select></label>
          <label>Адрес <input name="host" required /></label>
          <button>Добавить адрес</button>
        </form>
        <ul>
          <li :for={address <- @data.addresses}>
            {address.host} · DNS {address.dns} · HTTPS {address.https}
            <p :if={address.kind == :custom && address.ownership != :verified}>
              TXT _ritmica-verification.{address.host} = {address.verification_token}
            </p>
            <button phx-click="verify" phx-value-id={address.id}>Проверить</button>
            <button :if={!address.primary} phx-click="primary" phx-value-id={address.id}>Сделать основным</button>
          </li>
        </ul>
        <div :if={@data.page}>
          <p>Ревизия {@data.page.revision}</p>
          <form id="site-ready" phx-submit="ready">
            <input type="hidden" name="revision" value={@data.page.revision} />
            <label>Основание согласования <input name="reason" required /></label>
            <button>Отметить готовность</button>
          </form>
          <form :if={@data.page.ready_revision == @data.page.revision} id="site-publish" phx-submit="publish">
            <input type="hidden" name="revision" value={@data.page.revision} />
            <input type="hidden" name="key" value={@finish_key} />
            <button>Опубликовать</button>
          </form>
        </div>
      </section>
    </main>
    """
  end
end
