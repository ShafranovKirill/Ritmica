defmodule RitmicaWeb.StoresLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.FinanceLive, only: [message: 1]
  alias Ritmica.{Organizations, Payments, Workplace}

  @impl true
  def mount(_, _, socket),
    do: {:ok, assign(socket, data: nil, draft: %{}, error: nil, field_errors: %{}, notice: nil)}

  @impl true
  def handle_params(%{"org" => org}, _, socket) do
    {:noreply,
     socket
     |> assign(org: id(org), draft: %{}, error: nil, field_errors: %{}, notice: nil)
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)
    {:noreply, if(socket.assigns.data, do: command(event, params, socket), else: socket)}
  end

  defp refresh(%{assigns: %{actor: actor, work_token: token, org: org}} = socket) do
    case Workplace.authenticate(token, "operator") do
      {:ok, %{account_id: ^actor}} ->
        with true <- is_integer(org),
             {:ok, organization} <- Organizations.get_for_operator(actor, org),
             {:ok, stores} <- Payments.stores(actor, org, :operator) do
          assign(socket, data: %{org: organization, stores: stores})
        else
          {:error, reason} -> assign(socket, data: nil, error: message(reason))
          false -> assign(socket, data: nil, error: message(:not_found))
        end

      _ ->
        socket |> assign(data: nil, draft: %{}) |> redirect(to: "/operator/sign-in")
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, error: gettext("Ошибка загрузки. Повторите запрос."))
  end

  defp command(
         "register-store",
         %{"values" => values},
         %{assigns: %{data: %{org: org}}} = socket
       ) do
    receipt =
      if values["fiscal"] == "provider",
        do: %{"mode" => "provider", "vat_code" => id(values["vat"])},
        else: %{"mode" => "manual"}

    attrs = %{
      provider: values["provider"],
      account_ref: values["account_ref"],
      secret_ref: values["secret_ref"],
      mode: values["mode"],
      receipt_settings: receipt
    }

    write(
      socket,
      Map.delete(values, "secret_ref"),
      Payments.register_store(socket.assigns.actor, org.id, attrs)
    )
  end

  defp command(
         "activate-store",
         %{"id" => raw, "active" => value},
         %{assigns: %{data: %{org: org, stores: stores}}} = socket
       )
       when value in ["true", "false"] do
    case Enum.find(stores, &(&1.id == id(raw))) do
      nil ->
        assign(socket, error: message(:not_found))

      store ->
        write(
          socket,
          %{},
          Payments.set_store_active(socket.assigns.actor, org.id, store.id, value == "true")
        )
    end
  end

  defp command(_, _, socket), do: socket

  defp write(socket, _values, {:ok, _}),
    do:
      socket
      |> assign(notice: gettext("Операция сохранена."), error: nil, field_errors: %{}, draft: %{})
      |> refresh()

  defp write(socket, values, {:error, %Ecto.Changeset{errors: errors}} = result) do
    fields = RitmicaWeb.AdminFields.errors(result)

    fields =
      case errors[:account_ref] do
        {_, opts} ->
          if opts[:validation] == :format,
            do: Map.put(fields, "account_ref", gettext("Введите от 1 до 30 цифр.")),
            else: fields

        _ ->
          fields
      end

    assign(socket, error: nil, field_errors: fields, notice: nil, draft: values)
  end

  defp write(socket, values, {:error, reason}),
    do: assign(socket, error: message(reason), field_errors: %{}, notice: nil, draft: values)
end
