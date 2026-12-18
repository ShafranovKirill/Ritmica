defmodule Ritmica.Payments.Jobs do
  @moduledoc "Stable queue contract, including jobs created before the worker split."
  def enqueue(kind, id, organization_id, opts) when is_integer(organization_id),
    do:
      %{"kind" => to_string(kind), "id" => id, "organization_id" => organization_id}
      |> Oban.Job.new(
        Keyword.merge(
          [worker: "Ritmica.Payments.Worker", queue: :payments, max_attempts: 20],
          opts
        )
      )
      |> Oban.insert()
end
