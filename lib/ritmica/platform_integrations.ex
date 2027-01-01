defmodule Ritmica.PlatformIntegrations do
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.{Access, Audit, Repo}

  @primary_key {:provider, :string, autogenerate: false}
  @schema_prefix "public"
  schema "platform_integrations" do
    field(:payload, :binary, redact: true)
    field(:settings_revision, :binary_id)

    field(:check_status, Ecto.Enum,
      values: [
        :ok,
        :credentials_unavailable,
        :invalid_settings,
        :ip_denied,
        :rejected,
        :provider_unavailable
      ]
    )

    field(:checked_at, :utc_datetime_usec)
  end

  def status(actor) do
    Access.run_operator(actor, fn ->
      {:ok,
       Repo.all(from(i in __MODULE__, select: i.provider))
       |> Ritmica.Delivery.Relations.rows(
         :operator_integrations,
         {:account, actor},
         :integration,
         & &1
       )}
    end)
  end

  def connection_states(actor) do
    Access.run_operator(actor, fn ->
      rows =
        Repo.all(
          from(i in __MODULE__,
            select: {i.provider, map(i, [:check_status, :checked_at])}
          )
        )

      Ritmica.Delivery.Relations.rows(
        rows,
        :operator_integrations,
        {:account, actor},
        :integration,
        &elem(&1, 0)
      )

      {:ok, Map.new(rows)}
    end)
  end

  def save(actor, provider, params) when provider in ["regru", "dadata"] do
    with {:ok, {row, _receipt}} <- save_with_undo(actor, provider, params), do: {:ok, row}
  end

  def save_with_undo(actor, provider, params) when provider in ["regru", "dadata"] do
    Access.run_operator(actor, fn ->
      values = Map.take(params, credential_keys(provider))

      with true <- Ritmica.SecretDigest.configured?(),
           :ok <- validate_credentials(values, provider) do
        lock_provider(provider)
        previous = Repo.get(__MODULE__, provider, log: false)
        payload = Ritmica.SealedPayload.seal("platform:" <> provider, Jason.encode!(values))

        row = %__MODULE__{
          provider: provider,
          payload: payload,
          settings_revision: Ecto.UUID.generate()
        }

        with {:ok, saved} <-
               Repo.insert(row,
                 on_conflict:
                   {:replace, [:payload, :settings_revision, :check_status, :checked_at]},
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
          from(e in Ritmica.PlatformIntegrations.SaveEvent,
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
    current
    |> Ecto.Changeset.change(
      payload: previous.payload,
      settings_revision: Ecto.UUID.generate(),
      check_status: previous.check_status,
      checked_at: previous.checked_at
    )
    |> Repo.update(log: false)
  end

  def check_connection(actor, provider, params) when provider in ["regru", "dadata"] do
    values = Map.take(params, credential_keys(provider))

    if Enum.all?(values, fn {_, value} -> is_binary(value) and String.trim(value) == "" end),
      do: check_saved_connection(actor, provider),
      else: check_draft_connection(actor, provider, params)
  end

  def check_draft_connection(actor, provider, params) when provider in ["regru", "dadata"] do
    values = Map.take(params, credential_keys(provider))

    with :ok <- Access.operator(actor),
         :ok <- validate_credentials(values, provider),
         do: check_provider(provider, values)
  end

  def check_saved_connection(actor, provider) when provider in ["regru", "dadata"] do
    with :ok <- Access.operator(actor),
         %__MODULE__{} = row <- Repo.get(__MODULE__, provider, log: false) do
      result =
        with {:ok, values} <- decode_credentials(row),
             :ok <- validate_credentials(values, provider) do
          check_provider(provider, values)
        end

      # A slow check must not mark settings saved or restored by another operator as working.
      Access.run_operator(actor, fn ->
        lock_provider(provider)

        query =
          from(i in __MODULE__,
            where: i.provider == ^provider and i.settings_revision == ^row.settings_revision
          )

        status =
          case result do
            :ok -> :ok
            {:error, reason} -> reason
          end

        case Repo.update_all(query, set: [check_status: status, checked_at: DateTime.utc_now()]) do
          {1, _} -> {:ok, result}
          {0, _} -> {:error, :stale_settings}
        end
      end)
      |> case do
        {:ok, result} -> result
        {:error, _} = error -> error
      end
    else
      nil -> {:error, :credentials_unavailable}
      {:error, _} = error -> error
    end
  end

  defp credential_keys("regru"), do: ~w(username password)
  defp credential_keys("dadata"), do: ~w(token secret)

  defp validate_credentials(%{"token" => token} = values, "dadata") do
    if valid_credential?(token) and valid_credential?(Map.get(values, "secret", token)),
      do: :ok,
      else: {:error, :invalid_settings}
  end

  defp validate_credentials(values, provider) do
    if Enum.all?(credential_keys(provider), &valid_credential?(values[&1])),
      do: :ok,
      else: {:error, :invalid_settings}
  end

  defp valid_credential?(value),
    do: is_binary(value) and byte_size(value) in 1..1024 and String.trim(value) != ""

  defp check_provider("regru", %{"username" => username, "password" => password}) do
    http = Application.get_env(:ritmica, :reg_ru_http, Ritmica.ProviderJSON)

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
    decode_credentials(Repo.get(__MODULE__, provider, log: false))
  end

  defp decode_credentials(%__MODULE__{provider: provider, payload: payload}) do
    with {:ok, json} <- Ritmica.SealedPayload.open("platform:" <> provider, payload),
         {:ok, values} when is_map(values) <- Jason.decode(json) do
      {:ok, values}
    else
      _ -> {:error, :credentials_unavailable}
    end
  end

  defp decode_credentials(_), do: {:error, :credentials_unavailable}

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

  def address_details(actor, org, selected)
      when is_binary(selected) and byte_size(selected) in 5..510 do
    with :ok <- address_permission(actor, org),
         {:ok, %{"token" => token}} <- credentials("dadata"),
         {:ok, %{"suggestions" => [%{"value" => ^selected, "data" => data}]}} when is_map(data) <-
           address_suggestions(selected, 1, token) do
      point =
        with {:ok, lat} when lat >= -85 and lat <= 85 <- Ecto.Type.cast(:float, data["geo_lat"]),
             {:ok, lon} when lon >= -180 and lon <= 180 <- Ecto.Type.cast(:float, data["geo_lon"]) do
          %{lat: lat, lon: lon, precise: data["qc_geo"] in ["0", 0]}
        else
          _ -> nil
        end

      zone = iana_zone(data)

      {:ok,
       %{
         zone: if(is_binary(zone) and match?({:ok, _}, DateTime.now(zone)), do: zone),
         point: point
       }}
    else
      _ -> {:error, :suggestions_unavailable}
    end
  end

  def address_details(_, _, _), do: {:error, :suggestions_unavailable}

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
    http = Application.get_env(:ritmica, :dadata_http, Ritmica.ProviderJSON)

    http.post_json(
      "https://suggestions.dadata.ru/suggestions/api/4_1/rs/suggest/address",
      %{query: query, count: count},
      [{"authorization", "Token " <> token}]
    )
  end
end
