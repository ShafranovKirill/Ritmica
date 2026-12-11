defmodule Ritmica.PlatformIntegrations do
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.{Access, Audit, Repo}
  alias Ritmica.Mail.Crypto

  @primary_key {:provider, :string, autogenerate: false}
  @schema_prefix "public"
  schema "platform_integrations" do
    field(:payload, :binary, redact: true)
  end

  def status(actor) do
    Access.run_operator(actor, fn ->
      {:ok, Repo.all(from(i in __MODULE__, select: i.provider))}
    end)
  end

  def save(actor, provider, params) when provider in ["regru", "dadata"] do
    with {:ok, {row, _receipt}} <- save_with_undo(actor, provider, params), do: {:ok, row}
  end

  def save_with_undo(actor, provider, params) when provider in ["regru", "dadata"] do
    Access.run_operator(actor, fn ->
      values = Map.take(params, credential_keys(provider))

      with true <- Crypto.configured?(), :ok <- validate_credentials(values, provider) do
        lock_provider(provider)
        previous = Repo.get(__MODULE__, provider, log: false)
        payload = Crypto.seal("platform:" <> provider, Jason.encode!(values))
        row = %__MODULE__{provider: provider, payload: payload}

        with {:ok, saved} <-
               Repo.insert(row,
                 on_conflict: {:replace, [:payload]},
                 conflict_target: :provider,
                 log: false
               ),
             {:ok, event} <- Audit.record(actor, nil, "integration.#{provider}.saved") do
          # Only the LiveView process holds the previous encrypted value until expiry.
          {:ok,
           {saved,
            %{
              actor: actor,
              provider: provider,
              event: event.id,
              previous: previous,
              expires: System.monotonic_time(:second) + 30
            }}}
        end
      else
        _ -> {:error, :invalid_settings}
      end
    end)
  end

  def undo_save(actor, %{actor: actor, provider: provider} = receipt)
      when provider in ["regru", "dadata"] do
    Access.run_operator(actor, fn ->
      lock_provider(provider)
      actions = ["integration.#{provider}.saved", "integration.#{provider}.undone"]

      latest =
        Repo.one(
          from(e in Audit,
            where: e.action in ^actions and is_nil(e.organization_id),
            select: max(e.id)
          )
        )

      with true <- System.monotonic_time(:second) < receipt.expires and latest == receipt.event,
           %__MODULE__{} = current <- Repo.get(__MODULE__, provider, log: false),
           {:ok, _} <- restore_credentials(current, receipt.previous),
           {:ok, _} <- Audit.record(actor, nil, "integration.#{provider}.undone") do
        {:ok, :undone}
      else
        _ -> {:error, :undo_conflict}
      end
    end)
  end

  def undo_save(_, _), do: {:error, :forbidden}

  defp lock_provider(provider) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "platform_integrations." <> provider
    ])
  end

  defp restore_credentials(current, nil), do: Repo.delete(current, log: false)

  defp restore_credentials(current, previous) do
    current |> Ecto.Changeset.change(payload: previous.payload) |> Repo.update(log: false)
  end

  def check_connection(actor, provider, params) when provider in ["regru", "dadata"] do
    with :ok <- Access.operator(actor),
         {:ok, values} <- credentials_for_check(provider, params),
         :ok <- validate_credentials(values, provider) do
      check_provider(provider, values)
    end
  end

  defp credentials_for_check(provider, params) do
    values = Map.take(params, credential_keys(provider))

    if Enum.all?(values, fn {_, value} -> is_binary(value) and String.trim(value) == "" end),
      do: credentials(provider),
      else: {:ok, values}
  end

  defp credential_keys("regru"), do: ~w(username password)
  defp credential_keys("dadata"), do: ~w(token)

  defp validate_credentials(values, provider) do
    if Enum.all?(credential_keys(provider), fn key ->
         value = values[key]
         is_binary(value) and byte_size(value) in 1..1024 and String.trim(value) != ""
       end),
       do: :ok,
       else: {:error, :invalid_settings}
  end

  defp check_provider("regru", %{"username" => username, "password" => password}) do
    http = Application.get_env(:ritmica, :reg_ru_http, Ritmica.Channels.HTTP)

    case http.post("https://api.reg.ru/api/regru2/get_user_id", %{
           username: username,
           password: password,
           input_format: "json",
           output_format: "json",
           input_data: "{}"
         }) do
      {:ok, %{"result" => "success", "answer" => %{"user_id" => id}}}
      when (is_integer(id) and id >= 0) or (is_binary(id) and id != "") ->
        :ok

      {:ok, %{"error_code" => "ACCESS_DENIED_FROM_IP"}} ->
        {:error, :ip_denied}

      {:ok, %{"error_code" => code}}
      when code in [
             "IP_EXCEEDED_ALLOWED_CONNECTION_RATE",
             "ACCOUNT_EXCEEDED_ALLOWED_CONNECTION_RATE"
           ] ->
        {:error, :provider_unavailable}

      {:ok, %{"result" => "error"}} ->
        {:error, :rejected}

      {:error, :rejected} = error ->
        error

      _ ->
        {:error, :provider_unavailable}
    end
  end

  defp check_provider("dadata", %{"token" => token}) do
    case address_suggestions("Москва", 1, token) do
      {:ok, %{"suggestions" => suggestions}} when is_list(suggestions) -> :ok
      {:error, :rejected} = error -> error
      _ -> {:error, :provider_unavailable}
    end
  end

  def configured?(provider),
    do: Repo.exists?(from(i in __MODULE__, where: i.provider == ^provider))

  def credentials(provider) do
    with %__MODULE__{payload: payload} <- Repo.get(__MODULE__, provider, log: false),
         {:ok, json} <- Crypto.open("platform:" <> provider, payload) do
      Jason.decode(json)
    else
      _ -> {:error, :credentials_unavailable}
    end
  end

  def suggest(query) when is_binary(query) and byte_size(query) in 5..510 do
    with {:ok, %{"token" => token}} <- credentials("dadata"),
         {:ok, %{"suggestions" => suggestions}} when is_list(suggestions) <-
           address_suggestions(query, 5, token) do
      {:ok, for(%{"value" => address} <- suggestions, is_binary(address), do: address)}
    else
      _ -> {:error, :suggestions_unavailable}
    end
  end

  def suggest(_), do: {:ok, []}

  def resolve_address_zone(actor, org, selected, current, manual) do
    with :ok <- address_permission(actor, org) do
      cond do
        current != selected ->
          {:error, :stale_address}

        is_binary(manual) and manual != "" ->
          if match?({:ok, _}, DateTime.now(manual)),
            do: {:ok, {:manual, manual}},
            else: {:error, :invalid_zone}

        is_binary(selected) and byte_size(selected) in 5..510 ->
          selected_zone(selected)

        true ->
          {:ok, :manual_required}
      end
    end
  end

  defp address_permission(actor, nil), do: Ritmica.Access.operator(actor)

  defp address_permission(actor, org) do
    with {:ok, :allowed} <-
           Ritmica.Access.run(actor, org, :edit_branch, fn _ -> {:ok, :allowed} end),
         do: :ok
  end

  defp selected_zone(selected) do
    with {:ok, %{"token" => token}} <- credentials("dadata"),
         {:ok, %{"suggestions" => [%{"value" => ^selected, "data" => data}]}} <-
           address_suggestions(selected, 1, token),
         zone when is_binary(zone) <- iana_zone(data),
         {:ok, _} <- DateTime.now(zone) do
      {:ok, {:suggested, zone}}
    else
      _ -> {:ok, :manual_required}
    end
  end

  defp iana_zone(%{"timezone" => zone} = data) when is_binary(zone) and zone != "" do
    if String.contains?(zone, "/"), do: zone, else: iana_zone(Map.delete(data, "timezone"))
  end

  defp iana_zone(%{"region_iso_code" => region})
       when region in ["RU-MOW", "RU-MOS", "RU-SPE", "RU-LEN"], do: "Europe/Moscow"

  defp iana_zone(_), do: nil

  defp address_suggestions(query, count, token) do
    http = Application.get_env(:ritmica, :dadata_http, Ritmica.Channels.HTTP)

    http.post_json(
      "https://suggestions.dadata.ru/suggestions/api/4_1/rs/suggest/address",
      %{query: query, count: count},
      [{"authorization", "Token " <> token}]
    )
  end
end
