defmodule Ritmica.Payments.Worker do
  @moduledoc false
  use Oban.Worker, queue: :payments, max_attempts: 20
  defdelegate enqueue(kind, id, org, opts), to: Ritmica.Payments
  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"organization_id" => org_id} = args}) do
    with {:ok, org_id} <- cast_organization_id(org_id),
         do: perform_scoped(org_id, args)
  end

  def perform(_job), do: {:cancel, :unsupported_job}

  defp perform_scoped(org, %{"kind" => "shift", "id" => id}) do
    case Ritmica.OrganizationStorage.run(org, fn -> Ritmica.ShiftCancellations.process(id) end) do
      {:error, :unsupported_organization_schema} -> {:snooze, 60}
      {:ok, _} -> :ok
      {:error, :provider_mismatch} -> :ok
      result -> result
    end
  end

  defp perform_scoped(org, args), do: Ritmica.Payments.process_job(org, args)
  defp cast_organization_id(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp cast_organization_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 -> {:ok, id}
      _ -> {:error, :organization_required}
    end
  end

  defp cast_organization_id(_), do: {:error, :organization_required}
end
