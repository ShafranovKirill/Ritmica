defmodule Ritmica.Scheduling.Command do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.Repo

  @primary_key false
  schema "booking_commands" do
    field(:organization_id, :id, primary_key: true)
    field(:operation, :string, primary_key: true)
    field(:key, :string, primary_key: true, redact: true)
    field(:fingerprint, :binary, redact: true)
    field(:result, :map)
  end

  def run(org, operation, key, payload, execute, replay, opts \\ [])

  def run(org, operation, key, payload, execute, replay, opts)
      when is_binary(key) and byte_size(key) in 1..200 do
    if String.valid?(key) and not String.contains?(key, <<0>>) do
      claim(org, operation, key, payload, execute, replay, opts)
    else
      {:error, :invalid_idempotency_key}
    end
  end

  def run(_, _, _, _, _, _, _), do: {:error, :invalid_idempotency_key}

  defp claim(org, operation, key, payload, execute, replay, opts) do
    fields = %{organization_id: org, operation: operation, key: key}
    fingerprint = :crypto.hash(:sha256, :erlang.term_to_binary(payload, [:deterministic]))
    row = Map.put(fields, :fingerprint, fingerprint)

    case Repo.insert_all(__MODULE__, [row], Keyword.put(opts, :on_conflict, :nothing)) do
      {1, _} ->
        with {:ok, ids} <- execute.() do
          {1, _} =
            Repo.update_all(
              from(c in __MODULE__,
                where: c.organization_id == ^org and c.operation == ^operation and c.key == ^key
              ),
              [set: [result: %{"booking_ids" => ids}]],
              opts
            )

          {:ok, ids}
        end

      {0, _} ->
        case Repo.get_by!(__MODULE__, fields, opts) do
          %{fingerprint: ^fingerprint, result: %{"booking_ids" => ids}} -> replay.(ids)
          _ -> {:error, :idempotency_conflict}
        end
    end
  end
end
