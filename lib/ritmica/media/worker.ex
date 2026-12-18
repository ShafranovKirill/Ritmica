defmodule Ritmica.Media.Worker do
  @moduledoc false

  use Oban.Worker, queue: :media, max_attempts: 5

  alias Ritmica.Media.Processing

  @permanent_errors ~w(invalid_image unsupported_format animated too_many_pixels too_large invalid_crop encoding_failed unknown_preset upload_changed)a

  @impl true
  def perform(%Oban.Job{args: %{"org" => org, "id" => id}} = job) do
    case Processing.fetch_pending(org, id) do
      {:ok, asset} ->
        process_job(asset, job)

      {:error, :stale_asset} ->
        :ok
    end
  end

  defp process_job(asset, job) do
    case Processing.process(asset) do
      :ok ->
        :ok

      {:error, :stale_asset} ->
        Processing.discard_pending(asset)

      {:error, reason} when reason in @permanent_errors ->
        Processing.fail(asset, reason)

      {:error, reason} ->
        if job.attempt >= job.max_attempts, do: Processing.fail(asset, reason)
        {:error, reason}
    end
  rescue
    error ->
      if job.attempt >= job.max_attempts, do: Processing.fail(asset, :processing_failed)
      reraise error, __STACKTRACE__
  end
end
