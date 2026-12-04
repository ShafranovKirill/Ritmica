defmodule RitmicaWeb.FinanceLive.Issue do
  @moduledoc false
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.FinanceLive, only: [checkout_link: 1, message: 1, path: 4, type_summary: 1]
  alias Ritmica.{BenefitTypes, Customers, Workplace}

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket, draft: %{}, search: "", people: [], result: nil, error: nil, notice: nil)}
  end

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, Map.delete(assigns, :key))
    socket = assign_new(socket, :key, fn -> assigns.key end)

    socket =
      if socket.assigns.draft == %{} && assigns.customer,
        do: assign(socket, :draft, %{"customer" => to_string(assigns.customer)}),
        else: socket

    {:ok, load_people(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="admin-stack">
      <p :if={@error} class="work-alert" role="alert">{@error}</p>
      <p :if={@notice} class="work-alert" role="status">{@notice}</p>
      <% types = sale_types(@types, @section, @mode) %>
      <% selected_type = Enum.find(types, &(&1.id == id(@draft["type"]))) %>
      <p :if={types == []} class="work-empty">Создайте подходящий вид в разделе «Виды».</p>
      <form :if={types != []} id="finance-issue-search" phx-change="search" phx-target={@myself}>
        <.field name="q" label="Поиск клиента по имени" value={@search} maxlength="160" phx-debounce="250" />
      </form>
      <form :if={types != []} id="finance-issue" phx-change="draft" phx-submit="issue" phx-target={@myself} class="finance-form">
        <.field name="values[customer]" label="Клиент" type="select" value={@draft["customer"]}
          options={[{"Выберите клиента", ""} | Enum.map(@people, &{&1.name, &1.id})]} required />
        <.field name="values[type]" label="Вид" type="select" value={@draft["type"]}
          options={[{"Выберите вид", ""} | Enum.map(types, &{&1.name, &1.id})]} required />
        <p :if={selected_type} class="work-hint">{type_summary(selected_type)}</p>
        <.field :if={@mode == "sell"} name="values[store]" label="Магазин" type="select" value={@draft["store"]}
          options={[{"Выберите магазин", ""} | Enum.map(@stores, &{"#{&1.provider} · №#{&1.account_ref}", &1.id})]} required />
        <p :if={@mode == "sell"} class="work-hint">Абонемент появится у клиента после подтверждения оплаты.</p>
        <button class="work-button work-primary" phx-disable-with="Оформляем…">
          {if @mode == "sell", do: "Создать ссылку на оплату", else: "Выдать клиенту"}
        </button>
      </form>
      <.checkout_link :if={@result} checkout={@result} />
      <.link :if={@result} patch={path(@org, :payments, @branch, %{"detail" => @result.id, "op" => @key})}
        class="work-inline-link">Открыть платёж и обновить состояние</.link>
    </div>
    """
  end

  @impl true
  def handle_event("search", %{"q" => query}, socket)
      when is_binary(query) and byte_size(query) <= 640,
      do: {:noreply, socket |> assign(search: query) |> load_people()}

  def handle_event("draft", %{"values" => values}, socket) when is_map(values),
    do: {:noreply, change(socket, values)}

  def handle_event("issue", %{"values" => values}, socket) when is_map(values) do
    socket = change(socket, values)

    %{
      actor: actor,
      org: org,
      branch: branch,
      key: key,
      mode: mode,
      section: section,
      types: types,
      work_token: token
    } = socket.assigns

    store = if mode == "sell", do: id(values["store"])

    result =
      with {:ok, %{account_id: ^actor}} <- Workplace.authenticate(token, "staff"),
           type when is_integer(type) <- id(values["type"]),
           true <- Enum.any?(sale_types(types, section, mode), &(&1.id == type)),
           customer when is_integer(customer) <- id(values["customer"]),
           true <- mode != "sell" or is_integer(store) do
        BenefitTypes.issue(actor, org, branch, key, type, customer, store)
      else
        {:error, reason} -> {:error, reason}
        _ -> {:error, :invalid_input}
      end

    case result do
      {:ok, result} ->
        send(self(), :finance_record_changed)
        checkout = if is_map(result) and Map.has_key?(result, :payment_reference), do: result

        {:noreply,
         assign(socket,
           result: checkout,
           notice: "Операция сохранена.",
           error: nil,
           submitted: values
         )}

      {:error, reason} ->
        {:noreply, assign(socket, error: message(reason), notice: nil, result: nil)}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp change(socket, values) do
    socket =
      if socket.assigns[:submitted] && socket.assigns.submitted != values do
        assign(socket, key: Ecto.UUID.generate(), submitted: nil, result: nil, notice: nil)
      else
        socket
      end

    if socket.assigns.draft == values,
      do: socket,
      else: assign(socket, draft: values, error: nil)
  end

  defp load_people(%{assigns: a} = socket) do
    rows =
      with {:ok, %{account_id: actor}} when actor == a.actor <-
             Workplace.authenticate(a.work_token, "staff"),
           {:ok, %{rows: rows}} <- Customers.search(actor, a.org, a.branch, {:name, a.search}, 30) do
        selected_customer(rows, actor, a.org, a.branch, id(a.draft["customer"]))
      else
        _ -> []
      end

    assign(socket, people: rows)
  end

  def selected_customer(people, _, _, _, nil), do: people

  def selected_customer(people, actor, org, branch, customer) do
    with false <- Enum.any?(people, &(&1.id == customer)),
         {:ok, %{branch_id: ^branch} = person} <- Customers.get(actor, org, customer) do
      [person | people]
    else
      _ -> people
    end
  end

  defp sale_types(types, section, mode) do
    Enum.filter(types, fn t ->
      ((section == :passes and t.kind == :pass) or
         (section == :certificates and t.kind == :certificate)) and
        (mode != "sell" or (t.kind == :pass and t.currency == "RUB" and is_integer(t.price_minor)))
    end)
  end
end
