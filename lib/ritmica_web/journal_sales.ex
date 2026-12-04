defmodule RitmicaWeb.JournalSales do
  @moduledoc false
  use Phoenix.LiveComponent

  alias Ritmica.{Certificates, Customers, Passes, Workplace}

  @items [{"goods", "Товар"}, {"pass", "Абонемент"}, {"certificate", "Сертификат"}]

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       items: @items,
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
        <summary id="journal-sale-trigger" class="journal-control journal-icon-control" aria-label="Продажа" data-tooltip="Продажа">
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>
        </summary>
        <div class="journal-pop-panel">
          <small>Оформление</small>
          <button :for={{kind, label} <- @items} type="button" class="journal-control" phx-target={@myself} phx-click="open" phx-value-kind={kind}>{label}</button>
        </div>
      </details>
      <dialog open :if={@kind} id="journal-sale-dialog" phx-hook="GroupSheet" class="work-card journal-sale-dialog" aria-labelledby="sale-heading" data-return-focus="journal-sale-trigger">
        <div class="work-stack">
          <div class="sale-heading">
            <h2 id="sale-heading">{title(@kind, @stage)}</h2>
            <button type="button" class="journal-control journal-icon-control" data-group-close phx-target={@myself} phx-click="close" aria-label="Закрыть">×</button>
          </div>
          <p :if={@kind == "goods"} class="work-empty">Склад и каталог товаров в Ritmica пока недоступны.</p>
          <p :if={@stage == :start && @kind in ["certificate", "pass"]}>Ручная выдача без приёма оплаты. Оформите {if @kind == "pass", do: "абонемент на посещения", else: "сертификат с выбранным номиналом"} для клиента филиала.</p>
          <SaladUI.Button.button :if={@stage == :start && @kind != "goods"} class="work-button work-primary" phx-target={@myself} phx-click="prepare">Создать {if @kind == "pass", do: "абонемент", else: "сертификат"}</SaladUI.Button.button>
          <form :if={@stage == :form} class="work-stack" phx-target={@myself} phx-change="search" phx-submit="issue">
            <label class="work-field"><span>Поиск клиента</span><input name="query" type="search" value={@query} phx-debounce="250" placeholder="Имя или фамилия" /></label>
            <label class="work-field"><span>Клиент</span><select name="customer" required><option value="">Выберите клиента</option><option :for={person <- @people} value={person.id}>{person.name}</option></select></label>
            <label :if={@kind == "pass"} class="work-field"><span>Количество посещений</span><input name="visits" type="number" min="1" max="1000" required /></label>
            <label :if={@kind == "certificate"} class="work-field"><span>Номинал, ₽</span><input name="rubles" type="number" min="1" max="9999999999" required /></label>
            <label :if={@kind == "certificate"}><input name="partial" type="checkbox" /> Разрешить частичное погашение</label>
            <label :if={@kind == "certificate"}><input name="combine" type="checkbox" /> Разрешить доплату</label>
            <p class="work-subtitle">Без ограничения срока действия. Оплата отдельно.</p>
            <p :if={@error} role="alert" class="work-alert">{@error}</p>
            <SaladUI.Button.button class="work-button work-primary" phx-disable-with="Оформляем…">Выдать клиенту</SaladUI.Button.button>
          </form>
          <p :if={@stage == :done} role="status">{@result}</p>
        </div>
      </dialog>
    </div>
    """
  end

  defp title("goods", _), do: "Продажа товара"
  defp title("pass", _), do: "Абонемент"
  defp title("certificate", _), do: "Подарочный сертификат"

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
         result: "#{title(a.kind, :done)} №#{record.id} выдан клиенту."
       )}
    else
      _ ->
        {:noreply,
         assign(socket,
           error: "Не удалось оформить. Проверьте клиента, параметры и права доступа."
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
