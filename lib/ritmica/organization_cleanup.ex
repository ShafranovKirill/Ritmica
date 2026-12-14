defmodule Ritmica.OrganizationCleanup do
  @moduledoc false

  require Logger

  def run(worker, organizations, prune) do
    skipped =
      Enum.reduce(organizations, [], fn {org, input}, skipped ->
        case prune_organization(fn -> prune.(org, input) end) do
          {:ok, _} -> skipped
          {:error, reason} -> [{org, reason} | skipped]
        end
      end)

    Enum.each(skipped, fn {org, reason} ->
      :telemetry.execute(
        [:ritmica, :organization_cleanup, :skipped],
        %{count: 1},
        %{worker: worker, organization_id: org, reason: reason}
      )

      Logger.warning(
        "#{inspect(worker)} skipped cleanup for organization #{org}: #{inspect(reason)}"
      )
    end)

    if Enum.any?(skipped, fn {_, reason} -> retryable?(reason) end),
      do: {:error, :organization_cleanup_failed},
      else: :ok
  end

  defp prune_organization(prune) do
    case prune.() do
      {:ok, _} = success -> success
      {:error, reason} when is_atom(reason) -> {:error, reason}
      {:error, _} -> {:error, :cleanup_failed}
    end
  rescue
    _ in DBConnection.ConnectionError -> {:error, :database_connection_failed}
    error in Postgrex.Error -> {:error, error.postgres[:code] || :database_error}
  end

  defp retryable?(reason),
    do: reason not in [:unsupported_organization_schema, :not_found]
end
