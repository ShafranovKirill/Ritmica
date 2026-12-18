defmodule Ritmica.DataExchange.Worker do
  use Oban.Worker, queue: :analytics, unique: [period: :infinity, states: :incomplete]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"version" => 1, "organization_id" => org, "file_id" => id}}),
    do: Ritmica.DataExchange.ImportExecution.process(org, id)

  def perform(_job), do: {:cancel, :unsupported_job}
end
