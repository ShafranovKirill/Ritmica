defmodule RitmicaWeb.JournalSales do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  alias Ritmica.{BenefitTypes, Customers}
  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.FinanceFields, only: [type_summary: 1]
  import RitmicaWeb.JournalComponents, only: [journal_icon: 1]

  defp localized_items(),
    do: [
      {"goods", gettext("Товар"), "layers"},
      {"pass", gettext("Абонемент"), "clipboard-list"},
      {"certificate", gettext("Сертификат"), "gift"}
    ]

  @impl true
  def mount(socket) do
    socket = RitmicaWeb.WorkplaceAuth.guard_events(socket)

    {:ok,
     assign(socket,
       items: localized_items(),
       kind: nil,
       stage: :start,
       people: [],
       types: [],
       selected_customer: nil,
       selected_type: nil,
       query: "",
       error: nil,
       result: nil
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <div class="journal-sales">
        <SaladUI.Button.button id="journal-sale-trigger" type="button" variant="outline"
          class="journal-control journal-icon-control" aria-label={gettext("Продажа")} data-tooltip={gettext("Продажа")}
          aria-controls="journal-sale-menu" {%{popovertarget: "journal-sale-menu"}}>
          <.journal_icon name="plus" />
        </SaladUI.Button.button>
        <SaladUI.Menu.menu id="journal-sale-menu" class="journal-action-menu" popover="auto"
          role="group" aria-label={gettext("Продажа")}>
          <SaladUI.Menu.menu_group class="journal-action-group">
            <SaladUI.Button.button :for={{kind, label, icon} <- @items} type="button" variant="outline"
              class="journal-action" {%{popovertarget: "journal-sale-menu", popovertargetaction: "hide"}}
              phx-target={@myself} phx-click="open" phx-value-kind={kind}>
              <.journal_icon name={icon} /> <span>{label}</span>
            </SaladUI.Button.button>
          </SaladUI.Menu.menu_group>
        </SaladUI.Menu.menu>
      </div>
      <RitmicaWeb.WorkplaceControls.dialog open :if={@kind} id="journal-sale-dialog" phx-hook="GroupSheet" class="work-card journal-sale-dialog" aria-labelledby="sale-heading" data-return-focus="journal-sale-trigger">
        <div class="work-stack">
          <div class="sale-heading">
            <h2 id="sale-heading">{title(@kind, @stage)}</h2>
            <SaladUI.Button.button type="button" class="ritmica-dialog-close" data-group-close phx-target={@myself} phx-click="close" aria-label={gettext("Закрыть")}></SaladUI.Button.button>
          </div>
          <RitmicaWeb.WorkplaceControls.empty_state :if={@kind == "goods"}>{gettext("Склад и каталог товаров в Ritmica пока недоступны.")}</RitmicaWeb.WorkplaceControls.empty_state>
          <p :if={@stage == :start && @kind in ["certificate", "pass"]}>{gettext("Выдача клиенту по условиям компании. Использование только в этой локации.")}</p>
          <RitmicaWeb.WorkplaceControls.button :if={@stage == :start && @kind != "goods"} variant="primary" phx-target={@myself} phx-click="prepare">{gettext("Создать")} {if @kind == "pass", do: gettext("абонемент"), else: gettext("сертификат")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.empty_state :if={@stage == :form && @types == []}>{gettext("В компании пока нет подходящих видов для выдачи.")}</RitmicaWeb.WorkplaceControls.empty_state>
          <form :if={@stage == :form && @types != []} class="work-stack" phx-target={@myself} phx-change="search" phx-submit="issue">
            <RitmicaWeb.AdminFields.field type="search" name="query" label={gettext("Поиск клиента")}
              value={@query} phx-debounce="250" placeholder={gettext("Имя или фамилия")} />
            <RitmicaWeb.SelectField.select id="journal-sales-customer" name="customer" label={gettext("Клиент")} required><:option value="" label={gettext("Выберите клиента")} /><:option :for={person <- @people} value={person.id} selected={person.id == @selected_customer} label={person.name} /></RitmicaWeb.SelectField.select>
            <RitmicaWeb.SelectField.select id="journal-sales-type" name="type" label={gettext("Вид")} required><:option value="" label={gettext("Выберите вид")} /><:option :for={type <- @types} value={type.id} selected={type.id == @selected_type} label={"#{type.name}, #{type_summary(type)}"} /></RitmicaWeb.SelectField.select>
            <p class="work-subtitle">{gettext("Ручная выдача без приёма оплаты.")}</p>
            <RitmicaWeb.WorkplaceControls.alert :if={@error}>{@error}</RitmicaWeb.WorkplaceControls.alert>
            <RitmicaWeb.WorkplaceControls.button variant="primary" phx-disable-with={gettext("Оформляем…")}>{gettext("Выдать клиенту")}</RitmicaWeb.WorkplaceControls.button>
          </form>
          <RitmicaWeb.WorkplaceControls.toast :if={@stage == :done} kind="success">{@result}</RitmicaWeb.WorkplaceControls.toast>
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
    {:noreply,
     socket
     |> assign(
       stage: :form,
       key: Ecto.UUID.generate(),
       selected_customer: nil,
       selected_type: nil
     )
     |> load_types()
     |> search("")}
  end

  def handle_event("search", %{"query" => query} = params, %{assigns: %{stage: :form}} = socket)
      when is_binary(query) do
    socket =
      assign(socket,
        selected_customer: id(params["customer"]),
        selected_type: id(params["type"])
      )

    {:noreply, if(query == socket.assigns.query, do: socket, else: search(socket, query))}
  end

  def handle_event("issue", params, %{assigns: %{stage: :form} = a} = socket) do
    with customer when is_integer(customer) <- id(params["customer"]),
         type when is_integer(type) <- id(params["type"]),
         true <- Enum.any?(a.types, &(&1.id == type)),
         {:ok, record} <-
           BenefitTypes.issue(a.actor, a.organization.id, a.branch.id, a.key, type, customer, nil) do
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
      with {:ok, %{rows: rows}} <-
             Customers.search(a.actor, a.organization.id, a.branch.id, {:name, query}),
           do: rows

    assign(socket, query: query, people: if(is_list(rows), do: rows, else: []))
  end

  defp load_types(%{assigns: a} = socket) do
    types =
      with {:ok, types} <- BenefitTypes.list(a.actor, a.organization.id, a.branch.id) do
        Enum.filter(types, &(Atom.to_string(&1.kind) == a.kind))
      else
        _ -> []
      end

    assign(socket, types: types)
  end
end
