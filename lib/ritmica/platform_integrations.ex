defmodule Ritmica.PlatformIntegrations do
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Mail.Crypto

  @primary_key {:provider, :string, autogenerate: false}
  schema "platform_integrations" do
    field(:payload, :binary, redact: true)
  end

  def status(actor) do
    Access.run_operator(actor, fn ->
      {:ok, Repo.all(from(i in __MODULE__, select: i.provider))}
    end)
  end

  def save(actor, provider, params) when provider in ["regru", "dadata"] do
    Access.run_operator(actor, fn ->
      values = Map.take(params, credential_keys(provider))

      with true <- Crypto.configured?(),
           :ok <- validate_credentials(values, provider) do
        row = %__MODULE__{
          provider: provider,
          payload: Crypto.seal("platform:" <> provider, Jason.encode!(values))
        }

        Repo.insert(row,
          on_conflict: {:replace, [:payload]},
          conflict_target: :provider,
          log: false
        )
      else
        _ -> {:error, :invalid_settings}
      end
    end)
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

  defp address_suggestions(query, count, token) do
    http = Application.get_env(:ritmica, :dadata_http, Ritmica.Channels.HTTP)

    http.post_json(
      "https://suggestions.dadata.ru/suggestions/api/4_1/rs/suggest/address",
      %{query: query, count: count},
      [{"authorization", "Token " <> token}]
    )
  end
end
