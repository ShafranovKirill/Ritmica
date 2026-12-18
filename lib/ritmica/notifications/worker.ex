defmodule Ritmica.Notifications.Worker do
  use Oban.Worker, queue: :notifications

  @impl Oban.Worker
  def timeout(_job), do: :timer.seconds(15)

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"version" => 1, "organization_id" => org, "delivery_id" => id}
      }),
      do: Ritmica.Notifications.DeliveryAttempt.process(org, id)

  def perform(_job), do: {:cancel, :unsupported_job}
end
