defmodule Ritmica.Organizations.MapPreviewJob do
  @moduledoc false
  use Oban.Worker, queue: :media, max_attempts: 8

  alias Ritmica.Media
  alias Ritmica.Organizations.Directory

  def enqueue(_action, _branch, nil), do: :ok

  def enqueue(action, branch, version) do
    with {:ok, _} <-
           Oban.insert(
             new(%{
               action: action,
               org: branch.organization_id,
               branch: branch.id,
               version: version
             })
           ),
         do: :ok
  end

  @impl true
  def perform(%Oban.Job{
        args: %{"action" => action, "org" => org, "branch" => branch, "version" => version}
      }) do
    with true <- is_integer(org) and org > 0 and is_integer(branch) and branch > 0,
         {:ok, version} <- Ecto.UUID.cast(version) do
      ref = {org, branch, version}

      case action do
        "upload" -> upload(ref)
        "delete" -> remove_if_stale(ref)
        _ -> {:cancel, :invalid_map_preview_job}
      end
    else
      _ -> {:cancel, :invalid_map_preview_job}
    end
  end

  defp upload(ref) do
    case Directory.pending_map_preview(ref) do
      {:ok, %{webp: bytes}} when is_binary(bytes) ->
        with :ok <- Media.store_map_preview(ref, bytes),
             {:ok, updated} <- Directory.promote_map_preview(ref, bytes) do
          if updated == 1, do: :ok, else: remove_if_stale(ref)
        end

      {:ok, %{webp: nil}} ->
        :ok

      missing when missing in [{:ok, nil}, {:error, :not_found}] ->
        Media.delete_map_preview(ref)

      error ->
        error
    end
  end

  defp remove_if_stale(ref) do
    case Directory.pending_map_preview(ref) do
      missing when missing in [{:ok, nil}, {:error, :not_found}] -> Media.delete_map_preview(ref)
      {:ok, _} -> :ok
      error -> error
    end
  end
end
