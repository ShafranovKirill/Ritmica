defmodule RitmicaWeb.JournalSales do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  alias Ritmica.{Certificates, Customers, Passes, Workplace}

  defp localized_items(),
    do: [
      {"goods", gettext("Товар")},
      {"pass", gettext("Абонемент")},
      {"certificate", gettext("Сертификат")}
    ]

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       items: localized_items(),
       kind: nil,
       stage: :start,
       people: [],
       query: "",
       error: nil,
       result: nil
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <details class="journal-pop journal-sales">
        <summary id="journal-sale-trigger" class="journal-control journal-icon-control" aria-label={gettext("Продажа")} data-tooltip={gettext("Продажа")}>
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>
        </summary>
        <div class="journal-pop-panel">
          <small>{gettext("Оформление")}</small>
          <SaladUI.Button.button :for={{kind, label} <- @items} type="button" class="journal-control" phx-target={@myself} phx-click="open" phx-value-kind={kind}>{label}</SaladUI.Button.button>
        </div>
      </details>
      <RitmicaWeb.WorkplaceControls.dialog open :if={@kind} id="journal-sale-dialog" phx-hook="GroupSheet" class="work-card journal-sale-dialog" aria-labelledby="sale-heading" data-return-focus="journal-sale-trigger">
        <div class="work-stack">
          <div class="sale-heading">
            <h2 id="sale-heading">{title(@kind, @stage)}</h2>
            <SaladUI.Button.button type="button" class="journal-control journal-icon-control" data-group-close phx-target={@myself} phx-click="close" aria-label={gettext("Закрыть")}>×</SaladUI.Button.button>
          </div>
          <p :if={@kind == "goods"} class="work-empty">{gettext("Склад и каталог товаров в Ritmica пока недоступны.")}</p>
          <p :if={@stage == :start && @kind in ["certificate", "pass"]}>{gettext("Ручная выдача без приёма оплаты. Оформите")} {if @kind == "pass", do: gettext("абонемент на посещения"), else: gettext("сертификат с выбранным номиналом")} {gettext("для клиента филиала.")}</p>
          <SaladUI.Button.button :if={@stage == :start && @kind != "goods"} class="work-button work-primary" phx-target={@myself} phx-click="prepare">{gettext("Создать")} {if @kind == "pass", do: gettext("абонемент"), else: gettext("сертификат")}</SaladUI.Button.button>
          <form :if={@stage == :form} class="work-stack" phx-target={@myself} phx-change="search" phx-submit="issue">
            <SaladUI.Label.label class="work-field"><span>{gettext("Поиск клиента")}</span><RitmicaWeb.WorkplaceControls.input name="query" type="search" value={@query} phx-debounce="250" placeholder={gettext("Имя или фамилия")} /></SaladUI.Label.label>
            <SaladUI.Label.label class="work-field"><span>{gettext("Клиент")}</span><RitmicaWeb.WorkplaceControls.native_select name="customer" required><option value="">{gettext("Выберите клиента")}</option><option :for={person <- @people} value={person.id}>{person.name}</option></RitmicaWeb.WorkplaceControls.native_select></SaladUI.Label.label>
            <SaladUI.Label.label :if={@kind == "pass"} class="work-field"><span>{gettext("Количество посещений")}</span><SaladUI.Input.input name="visits" type="number" min="1" max="1000" required /></SaladUI.Label.label>
            <SaladUI.Label.label :if={@kind == "certificate"} class="work-field"><span>{gettext("Номинал, ₽")}</span><SaladUI.Input.input name="rubles" type="number" min="1" max="9999999999" required /></SaladUI.Label.label>
            <SaladUI.Label.label :if={@kind == "certificate"}><RitmicaWeb.WorkplaceControls.checkbox name="partial" /> {gettext("Разрешить частичное погашение")}</SaladUI.Label.label>
            <SaladUI.Label.label :if={@kind == "certificate"}><RitmicaWeb.WorkplaceControls.checkbox name="combine" /> {gettext("Разрешить доплату")}</SaladUI.Label.label>
            <p class="work-subtitle">{gettext("Без ограничения срока действия. Оплата отдельно.")}</p>
            <p :if={@error} role="alert" class="work-alert">{@error}</p>
            <SaladUI.Button.button class="work-button work-primary" phx-disable-with={gettext("Оформляем…")}>{gettext("Выдать клиенту")}</SaladUI.Button.button>
          </form>
          <p :if={@stage == :done} role="status">{@result}</p>
        </div>
      </RitmicaWeb.WorkplaceControls.dialog>
    </div>
    """
  end

  defp title("goods", _), do: gettext("Продажа товара")
  defp title("pass", _), do: gettext("Абонемент")
  defp title("certificate", _), do: gettext("Подарочный сертификат")

  @impl true
  def handle_event("open", %{"kind" => kind}, socket)
      when kind in ["goods", "pass", "certificate"] do
    {:noreply, assign(socket, kind: kind, stage: :start, query: "", result: nil, error: nil)}
  end

  def handle_event("close", _, socket),
    do: {:noreply, assign(socket, kind: nil, stage: :start, people: [])}

  def handle_event("prepare", _, %{assigns: %{kind: kind, stage: :start}} = socket)
      when kind in ["pass", "certificate"] do
    {:noreply, socket |> assign(stage: :form, key: Ecto.UUID.generate()) |> search("")}
  end

  def handle_event("search", %{"query" => query}, %{assigns: %{stage: :form}} = socket)
      when is_binary(query) do
    {:noreply, if(query == socket.assigns.query, do: socket, else: search(socket, query))}
  end

  def handle_event("issue", params, %{assigns: %{stage: :form} = a} = socket) do
    with {:ok, %{account_id: actor}} when actor == a.actor <-
           Workplace.authenticate(a.work_token, a.purpose),
         value when is_binary(value) <- params["customer"],
         {id, ""} <- Integer.parse(value),
         true <- Enum.any?(a.people, &(&1.id == id)),
         {:ok, record} <- issue(a, id, params) do
      {:noreply,
       assign(socket,
         stage: :done,
         result:
           gettext("%{item} №%{record_id} выдан клиенту.",
             item: title(a.kind, :done),
             record_id: record.id
           )
       )}
    else
      _ ->
        {:noreply,
         assign(socket,
           error: gettext("Не удалось оформить. Проверьте клиента, параметры и права доступа.")
         )}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp search(socket, query) do
    a = socket.assigns

    rows =
      with {:ok, %{account_id: actor}} when actor == a.actor <-
             Workplace.authenticate(a.work_token, a.purpose),
           {:ok, %{rows: rows}} <-
             Customers.search(a.actor, a.organization.id, a.branch.id, {:name, query}),
           do: rows

    assign(socket, query: query, people: if(is_list(rows), do: rows, else: []))
  end

  defp issue(%{kind: "pass"} = a, id, %{"visits" => value}) when is_binary(value) do
    with {visits, ""} <- Integer.parse(value),
         do: Passes.issue(a.actor, a.organization.id, a.key, id, %{visits: visits})
  end

  defp issue(%{kind: "certificate"} = a, id, %{"rubles" => value} = p) when is_binary(value) do
    with {rubles, ""} when rubles in 1..9_999_999_999 <- Integer.parse(value) do
      Certificates.issue(a.actor, a.organization.id, a.key, id, rubles * 100, "RUB", %{
        expires_on: nil,
        partial: p["partial"] == "on",
        combine: p["combine"] == "on"
      })
    end
  end

  defp issue(_, _, _), do: {:error, :invalid_input}
end
