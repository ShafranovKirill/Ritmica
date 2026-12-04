defmodule Ritmica.Scheduling.Recurrence do
  @moduledoc false
  alias Ritmica.Scheduling.Calendar

  def weekly(branch, %Date{} = first_day, %Time{} = time, count, step)
      when is_integer(count) and count in 1..104 and is_integer(step) and step in 1..52 do
    results =
      for index <- 0..(count - 1) do
        day = Date.add(first_day, index * step * 7)

        case Calendar.local_times(day, time, branch) do
          [starts_at] -> {:ok, starts_at}
          _ -> {:error, day}
        end
      end

    case for({:error, day} <- results, do: day) do
      [] -> {:ok, for({:ok, starts_at} <- results, do: starts_at)}
      days -> {:error, {:ambiguous_or_missing_local_time, days}}
    end
  end

  def weekly(_, _, _, _, _), do: {:error, :invalid_recurrence}
end
