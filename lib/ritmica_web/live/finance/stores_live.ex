defmodule RitmicaWeb.StoresLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.FinanceLive, only: [message: 1]
  alias Ritmica.{Organizations, Payments, Workplace}

  def path(org), do: "/admin/organizations/#{org}/network/settings/payments"

  def path(org, nil), do: path(org)
  def path(org, bid), do: path(org) <> "?branch=#{bid}"

  def available?(org),
    do: :payments in org.enabled_blocks && Ritmica.Permissions.available?(org, :payment_stores)

  @impl true
  def mount(_, _, socket),
    do: {:ok, assign(socket, data: nil, draft: %{}, error: nil, field_errors: %{}, notice: nil)}

  @impl true
  def handle_params(%{"org" => org} = params, _, socket) do
    {:noreply,
     socket
     |> assign(
       org: id(org),
       source: params["branch"],
       draft: %{},
       error: nil,
       field_errors: %{},
       notice: nil
     )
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
    case Workplace.authenticate(token, "staff") do
      {:ok, %{account_id: ^actor}} ->
        with true <- is_integer(org),
             {:ok, stores} <- Payments.stores(actor, org, :settings),
             {:ok, organizations} <- Organizations.list_for_account(actor),
             {:ok, branches} <- Organizations.list_branches(actor, org),
             %{} = organization <- Enum.find(organizations, &(&1.id == org)) do
          assign(socket,
            error: nil,
            data: %{
              org: organization,
              stores: stores,
              branch: RitmicaWeb.NetworkWorkspace.source(branches, socket.assigns.source)
            }
          )
        else
          {:error, reason} -> assign(socket, data: nil, error: message(reason))
          _ -> assign(socket, data: nil, error: message(:not_found))
        end

      _ ->
        socket |> assign(data: nil, draft: %{}) |> redirect(to: "/admin/sign-in")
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

    write(
      socket,
      Map.take(values, ~w(account_ref fiscal vat mode)),
      Payments.connect_store(
        socket.assigns.actor,
        org.id,
        values["account_ref"],
        values["secret_key"],
        values["mode"],
        receipt
      )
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
          Payments.change_store_active(socket.assigns.actor, org.id, store.id, value == "true")
        )
    end
  end

  defp command(_, _, socket), do: socket

  defp write(socket, _values, {:ok, _}),
    do:
      socket
      |> push_event("admin:saved", %{id: "finance-register-store", reset: true})
      |> assign(notice: gettext("Операция сохранена."), error: nil, field_errors: %{}, draft: %{})
      |> refresh()

  defp write(socket, values, {:error, %Ecto.Changeset{} = changeset}) do
    fields =
      if Enum.any?(changeset.errors, fn {_, {_, opts}} -> opts[:constraint] == :unique end),
        do: %{"account_ref" => gettext("Магазин с этим shopId уже подключён.")},
        else: RitmicaWeb.AdminFields.errors({:error, changeset})

    assign(socket, error: nil, field_errors: fields, notice: nil, draft: values)
  end

  defp write(socket, values, {:error, reason})
       when reason in [
              :invalid_shop_input,
              :invalid_shop_credentials,
              :shop_mode_mismatch,
              :invalid_fiscal_settings
            ] do
    {field, text} =
      case reason do
        :invalid_shop_input ->
          if is_binary(values["account_ref"]) &&
               Regex.match?(~r/\A[0-9]{1,30}\z/, values["account_ref"]),
             do: {"secret_key", gettext("Проверьте секретный ключ и режим магазина.")},
             else: {"account_ref", gettext("Введите от 1 до 30 цифр.")}

        :invalid_shop_credentials ->
          {"secret_key",
           gettext("ЮKassa не подтвердила магазин. Проверьте shopId, ключ и статус магазина.")}

        :shop_mode_mismatch ->
          {"mode", gettext("Выберите режим, который указан в ЮKassa для этого магазина.")}

        :invalid_fiscal_settings ->
          {"vat", gettext("Введите код НДС от 1 до 12.")}
      end

    assign(socket, error: nil, field_errors: %{field => text}, notice: nil, draft: values)
  end

  defp write(socket, values, {:error, :provider_unavailable}),
    do:
      assign(socket,
        error: gettext("ЮKassa недоступна. Повторите проверку позже."),
        notice: nil,
        draft: values
      )

  defp write(socket, values, {:error, reason}),
    do: assign(socket, error: message(reason), field_errors: %{}, notice: nil, draft: values)
end
