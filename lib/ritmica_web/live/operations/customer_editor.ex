defmodule RitmicaWeb.OperationsLive.CustomerEditor do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, options: 1]
  import RitmicaWeb.WorkplaceScope, only: [authenticated?: 1]
  alias Ritmica.Customers
  alias RitmicaWeb.{AdminFields, CustomerPicker}

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       purpose: "staff",
       draft: %{},
       errors: %{},
       notice: nil,
       duplicate: nil,
       stale?: false,
       key: Ecto.UUID.generate()
     )}
  end

  @impl true
  def update(%{data: data} = assigns, socket) do
    client = data[:client]
    socket = assign_new(socket, :expected, fn -> client && client.updated_at end)
    {:ok, socket |> assign(assigns) |> assign(client: client)}
  end

  @impl true
  def handle_event("save-client", params, socket) do
    if authenticated?(socket) do
      {:noreply, save(socket, params)}
    else
      {:noreply, RitmicaWeb.WorkplaceAuth.expired(socket)}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp save(socket, %{"key" => key} = params) when key == socket.assigns.key do
    %{actor: actor, data: %{org: org, branch: branch}, client: client, expected: expected} =
      socket.assigns

    attrs = Map.take(params, ~w(name phone contact_email birth_date performer_id))
    attrs = if client, do: Map.put_new(attrs, "name", client.name), else: attrs

    result =
      cond do
        is_nil(client) ->
          with {:ok, valid} <- CustomerPicker.contact_attrs(attrs) do
            Customers.create(actor, org.id, branch.id, valid, key)
          end

        Map.has_key?(attrs, "phone") ->
          with {:ok, valid} <- CustomerPicker.contact_attrs(attrs, international?(client)) do
            Customers.update(actor, org.id, client.id, valid, expected, key)
          end

        true ->
          Customers.update(
            actor,
            org.id,
            client.id,
            CustomerPicker.optional_name(attrs),
            expected,
            key
          )
      end

    case result do
      {:ok, saved} ->
        send(self(), {:customer_saved, socket.assigns.id, saved.id})
        push_event(socket, "editor:saved", %{id: "customer-editor"})

      {:error, :stale_customer} ->
        case Customers.get(actor, org.id, client.id) do
          {:ok, %{branch_id: branch_id} = current} when branch_id == branch.id ->
            socket
            |> assign(
              client: current,
              expected: current.updated_at,
              stale?: true,
              key: Ecto.UUID.generate()
            )
            |> invalid({:error, :stale_customer}, attrs)

          _ ->
            send(self(), :workplace_access_changed)
            socket
        end

      {:error, reason} when reason in [:forbidden, :not_found] ->
        send(self(), :workplace_access_changed)
        socket

      error ->
        invalid(socket, error, attrs)
    end
  rescue
    DBConnection.ConnectionError ->
      invalid(
        socket,
        {:error, :offline},
        Map.take(params, ~w(name phone contact_email birth_date performer_id))
      )
  end

  defp save(socket, _), do: socket

  defp invalid(socket, {:error, :customer_exists}, attrs) do
    socket
    |> assign(
      notice: nil,
      errors: %{"phone" => RitmicaWeb.CustomerPicker.duplicate_message()},
      draft: attrs,
      duplicate: System.unique_integer([:positive])
    )
    |> push_event("editor:invalid", %{id: "customer-editor"})
  end

  defp invalid(socket, {:error, reason} = error, attrs) do
    socket
    |> assign(
      duplicate: nil,
      notice: message(reason),
      errors: AdminFields.errors(error),
      draft: attrs
    )
    |> push_event("editor:invalid", %{id: "customer-editor"})
  end

  defp message(:stale_customer),
    do: gettext("Карточку изменили в другом окне. Сверьте текущие данные перед сохранением.")

  defp message(:offline), do: gettext("Не удалось подтвердить сохранение. Повторите попытку.")
  defp message(%Ecto.Changeset{}), do: gettext("Проверьте выделенные поля.")
  defp message(_), do: gettext("Операцию не удалось выполнить. Повторите попытку.")

  @impl true
  def render(assigns) do
    ~H"""
    <div id={"customer-editor-#{@id}"} class="admin-stack">
      <RitmicaWeb.WorkplaceControls.toast :if={@duplicate} id={"duplicate-customer-#{@duplicate}"} kind="error">{@errors["phone"]}</RitmicaWeb.WorkplaceControls.toast>
      <RitmicaWeb.WorkplaceControls.toast :if={@notice}>{@notice}</RitmicaWeb.WorkplaceControls.toast>
      <p :if={@stale?} class="work-hint">
        {gettext("Текущие данные:")} {@client.name}<span :if={@client.phone}> {@client.phone}</span> {person_name(@data.people, @client.performer_id)}
      </p>
      <form id="customer-editor" data-admin-editor data-editor-key={@key} phx-submit="save-client" phx-target={@myself} class={["admin-stack", @client && "work-card admin-card"]}>
        <input type="hidden" name="key" value={@key} />
        <h3 :if={@client}>{gettext("Изменить клиента")}</h3>
        <.field name="name" label={gettext("Имя")} maxlength="160" value={Map.get(@draft, "name", @client && @client.name)} error={@errors["name"]} />
        <.field :if={is_nil(@client) || @data.org.role == :owner || @data.org.view_contacts} name="contact_email" label={gettext("Email")} type="email" maxlength="254" value={Map.get(@draft, "contact_email", @client && @client.contact_email)} error={@errors["contact_email"]} />
        <.field :if={@data.org.role == :owner || @data.org.view_contacts} name="birth_date" type="date" label={gettext("Дата рождения")} max={Date.utc_today()} value={Map.get(@draft, "birth_date", @client && @client.birth_date)} error={@errors["birth_date"]} />
        <CustomerPicker.phone_field :if={is_nil(@client) || @data.org.role == :owner || @data.org.view_contacts}
          id="customer-editor-phone"
          value={Map.get(@draft, "phone", @client && @client.phone)} error={@errors["phone"]} />
        <.field name="performer_id" staff={@data.people} label={gettext("Исполнитель")} type="select" options={[{gettext("Без назначения"), ""} | options(@data.people)]} value={Map.get(@draft, "performer_id", @client && @client.performer_id)} error={@errors["performer_id"]} />
        <div class="admin-actions">
          <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Сохранить")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.action_link patch={@cancel_path} variant="outline">{gettext("Отмена")}</RitmicaWeb.WorkplaceControls.action_link>
        </div>
      </form>
    </div>
    """
  end

  defp international?(%{phone: "+" <> digits}), do: not String.starts_with?(digits, "7")
  defp international?(_), do: false

  defp person_name(people, id) do
    Enum.find_value(people, "—", fn person -> if person.id == id, do: person.name end)
  end
end
