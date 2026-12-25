defmodule RitmicaWeb.FinanceLive.Ledger do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  import RitmicaWeb.AdminFields, only: [id: 1]
  import RitmicaWeb.FinanceFields, only: [parse_date: 1]
  alias Ritmica.{Payments, Registries}
  alias Ritmica.Organizations.BranchTime, as: Calendar

  def load(:cash, org, branch, actor, params, people) do
    with {:ok, period} <- period(params, branch),
         {:ok, page} <-
           Payments.journal(
             actor,
             org.id,
             branch.id,
             Map.merge(period, %{
               direction: if(params["sort"] == "newest", do: :desc, else: :asc),
               after_id: id(params["after"]) || 0,
               people: people,
               customer_id: identifier(params["customer"]),
               actor_id: identifier(params["actor"]),
               status: RitmicaWeb.FinanceFields.status(params["status"]),
               refund: %{"refund" => true, "charge" => false}[params["operation"]],
               source: %{"cash" => :cash, "online" => :online}[params["source"]]
             })
           ) do
      {:ok, page}
    end
  end

  def load(section, org, branch, actor, params, _people) when section in [:payments, :receipts] do
    with {:ok, period} <- period(params, branch) do
      opts =
        Map.merge(period, %{
          branch_id: branch.id,
          direction: if(params["sort"] == "newest", do: :desc, else: :asc),
          after_id: id(params["after"]) || 0,
          status: RitmicaWeb.FinanceFields.status(params["status"])
        })

      with {:ok, page} <- Registries.list(actor, org.id, section, opts) do
        {:ok, Map.put(page, :detail, detail(actor, org.id, branch.id, section, params["detail"]))}
      end
    end
  end

  defp identifier(value) when value in [nil, ""], do: nil
  defp identifier(value), do: id(value) || :invalid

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
    with {:ok, from} <- filter_date(params, "from"),
         {:ok, until} <- filter_date(params, "until"),
         :ok <- date_order(from, until) do
      {:ok,
       %{
         from: if(from, do: elem(Calendar.bounds(from, branch), 0)),
         until: if(until, do: elem(Calendar.bounds(until, branch), 1))
       }}
    end
  end

  defp filter_date(params, field) do
    case parse_date(params[field]) do
      {:ok, _} = date -> date
      _ -> {:error, {:invalid_period, field, gettext("Укажите корректную дату.")}}
    end
  end

  defp date_order(%Date{} = from, %Date{} = until) do
    if Date.after?(from, until),
      do:
        {:error,
         {:invalid_period, "until", gettext("Дата окончания должна быть не раньше начала.")}},
      else: :ok
  end

  defp date_order(_, _), do: :ok
end
