defmodule RitmicaWeb.FinanceLive.Ledger do
  @moduledoc false

  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.FinanceLive, only: [parse_date: 1]
  alias Ritmica.{Payments, Registries}
  alias Ritmica.Scheduling.Calendar

  def load(:cash, org, branch, actor, params) do
    with {:ok, period} <- period(params, branch),
         {:ok, page} <-
           Payments.journal(
             actor,
             org.id,
             branch.id,
             Map.merge(period, %{
               after_id: id(params["after"]) || 0,
               source: %{"cash" => :cash, "online" => :online}[params["source"]]
             })
           ) do
      {:ok, page}
    end
  end

  def load(section, org, branch, actor, params) when section in [:payments, :receipts] do
    with {:ok, period} <- period(params, branch) do
      opts =
        Map.merge(period, %{
          branch_id: branch.id,
          after_id: id(params["after"]) || 0,
          status: RitmicaWeb.FinanceLive.status(params["status"])
        })

      with {:ok, page} <- Registries.list(actor, org.id, section, opts) do
        {:ok, Map.put(page, :detail, detail(actor, org.id, branch.id, section, params["detail"]))}
      end
    end
  end

  defp detail(_, _, _, _, nil), do: nil

  defp detail(actor, org, branch, :payments, raw) do
    case Payments.operation_details(actor, org, branch, id(raw)) do
      {:ok, data} -> data
      _ -> :missing
    end
  end

  defp detail(actor, org, branch, :receipts, raw) do
    with record when is_integer(record) <- id(raw),
         {:ok, %{rows: [row]}} <-
           Registries.list(actor, org, :receipts, %{branch_id: branch, id: record}) do
      row
    else
      _ -> :missing
    end
  end

  defp period(params, branch) do
    with {:ok, from} <- parse_date(params["from"]),
         {:ok, until} <- parse_date(params["until"]),
         true <- is_nil(from) or is_nil(until) or Date.compare(from, until) != :gt do
      {:ok,
       %{
         from: if(from, do: elem(Calendar.bounds(from, branch), 0)),
         until: if(until, do: elem(Calendar.bounds(until, branch), 1))
       }}
    else
      _ -> {:error, :invalid_filters}
    end
  end
end
