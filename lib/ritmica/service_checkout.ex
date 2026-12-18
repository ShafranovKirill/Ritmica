defmodule Ritmica.ServiceCheckout do
  @moduledoc "Synchronize checkout settings before the service transaction commits."
  def save_service(actor, org, previous, attrs, scope, rows) do
    Ritmica.Catalog.ServiceChange.save(actor, org, previous, attrs, scope, rows, fn service ->
      sync_prepayment(actor, org, previous, service)
    end)
  end

  defp sync_prepayment(actor, org, previous, service) do
    if service.prepayment_required != ((previous && previous.prepayment_required) || false) do
      case Ritmica.Payments.sync_service_prepayment(
             actor,
             org,
             service.id,
             service.prepayment_required
           ) do
        {:ok, _} -> :ok
        other -> other
      end
    else
      :ok
    end
  end
end
