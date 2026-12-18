defmodule Ritmica.Reports.Finance do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Payments.CashEntry
  alias Ritmica.LocalTime, as: Calendar

  def cash_journal(actor, org, %Date{} = start, %Date{} = stop, time_zone)
      when is_binary(time_zone) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn _ ->
      with {:ok, days} <- Ritmica.ReportMetrics.validate_period(start, stop),
           true <- time_zone in Tzdata.zone_list() do
        {left, right} = bounds(days, %{time_zone: time_zone})

        entries =
          Repo.all(
            from(e in CashEntry,
              where:
                e.organization_id == ^org and
                  e.inserted_at >= ^left and e.inserted_at < ^right,
              order_by: e.id
            )
          )

        {:ok,
         %{
           entries: entries,
           totals: amounts(Enum.map(entries, &{&1.currency, &1.kind, &1.amount_minor}))
         }}
      else
        false -> {:error, :invalid_time_zone}
        error -> error
      end
    end)
  end

  defdelegate revenue(ids), to: Ritmica.Payments.Revenue
  defdelegate with_revenue(query), to: Ritmica.Payments.Revenue
  defdelegate grouped_visits(query), to: Ritmica.Payments.Revenue
  defdelegate by_visit(query, key), to: Ritmica.Payments.Revenue
  defdelegate amounts(entries), to: Ritmica.Payments.Revenue
  defdelegate minor_integer(amount), to: Ritmica.Payments.Revenue

  defp bounds(days, branch) do
    {left, _} = Calendar.bounds(days.first, branch)
    {_, right} = Calendar.bounds(days.last, branch)
    {left, right}
  end
end
