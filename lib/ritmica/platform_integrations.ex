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
      keys = if provider == "regru", do: ~w(username password), else: ~w(token)
      values = Map.take(params, keys)

      with true <- Crypto.configured?(),
           true <-
             Enum.all?(keys, fn k ->
               is_binary(values[k]) && byte_size(values[k]) in 1..1024 &&
                 String.trim(values[k]) != ""
             end) do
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
    http = Application.get_env(:ritmica, :dadata_http, Ritmica.Channels.HTTP)

    with {:ok, %{"token" => token}} <- credentials("dadata"),
         {:ok, %{"suggestions" => suggestions}} when is_list(suggestions) <-
           http.post_json(
             "https://suggestions.dadata.ru/suggestions/api/4_1/rs/suggest/address",
             %{query: query, count: 5},
             [{"authorization", "Token " <> token}]
           ) do
      {:ok, for(%{"value" => address} <- suggestions, is_binary(address), do: address)}
    else
      _ -> {:error, :suggestions_unavailable}
    end
  end

  def suggest(_), do: {:ok, []}
end
