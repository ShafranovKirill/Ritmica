defmodule Ritmica.Command do
  @moduledoc """
  Claim an organization-scoped key inside the authorized caller's transaction.
  The caller must roll back on error. Only matching payloads can replay a saved result.
  """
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
      fields = %{organization_id: org, operation: operation, key: key}

      case claim(fields, fingerprint(payload), opts) do
        :claimed ->
          with {:ok, ids} <- execute.() do
            {1, _} =
              Repo.update_all(
                from(c in __MODULE__,
                  where: c.organization_id == ^org and c.operation == ^operation and c.key == ^key
                ),
                [set: [result: encode(ids)]],
                opts
              )

            {:ok, ids}
          end

        {:saved, result} ->
          decode(result, replay)

        :conflict ->
          {:error, :idempotency_conflict}
      end
    else
      {:error, :invalid_idempotency_key}
    end
  end

  def run(_, _, _, _, _, _, _), do: {:error, :invalid_idempotency_key}

  defp claim(fields, fingerprint, opts) do
    row = Map.put(fields, :fingerprint, fingerprint)

    case Repo.insert_all(__MODULE__, [row], Keyword.put(opts, :on_conflict, :nothing)) do
      {1, _} ->
        :claimed

      {0, _} ->
        case Repo.get_by!(__MODULE__, fields, opts) do
          %{fingerprint: ^fingerprint, result: result} -> {:saved, result}
          _ -> :conflict
        end
    end
  end

  defp fingerprint(payload),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(payload, [:deterministic]))

  # Stored by every operation, including payments and customer updates.
  defp encode(ids), do: %{"booking_ids" => ids}
  defp decode(%{"booking_ids" => ids}, replay), do: replay.(ids)
  defp decode(_, _), do: {:error, :idempotency_conflict}
end
