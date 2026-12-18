defmodule Ritmica.Scheduling.PostSlots do
  @moduledoc false
  alias Ritmica.{Access, Scheduling}
  alias Ritmica.Scheduling.Calendar

  def collect(actor, member, selections) do
    Enum.reduce_while(selections, {:ok, []}, fn selection, {:ok, slots} ->
      case find_slot(actor, member, selection) do
        {:ok, slot} -> {:cont, {:ok, [slot | slots]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, slots} ->
        {:ok, Enum.sort_by(slots, fn {slot, _} -> DateTime.to_unix(slot.starts_at) end)}

      error ->
        error
    end
  end

  defp find_slot(actor, member, %{
         branch_id: branch,
         service_id: service,
         performer_id: performer,
         starts_at: %DateTime{} = time
       })
       when is_integer(performer) and is_integer(service) do
    with {:ok, branch} <- Access.branch(member, branch),
         day = Calendar.local_date(time, branch),
         {:ok, available} <-
           Scheduling.availability(
             actor,
             member.organization_id,
             branch.id,
             service,
             day,
             performer
           ),
         {:ok, slot} <-
           Access.found(
             Enum.find(available.slots, &(DateTime.compare(&1.starts_at, time) == :eq))
           ) do
      {:ok,
       {Map.take(slot, [:starts_at, :service_name, :performer_name]),
        Map.take(branch, [:name, :time_zone])}}
    end
  end

  defp find_slot(_, _, _), do: {:error, :invalid_selection}
end
