defmodule Ritmica.Scheduling.WorkdayTemplate do
  @moduledoc false

  def defaults do
    %{
      "pattern" => "manual",
      "status" => "working",
      "weekdays" => ["1", "2", "3", "4", "5"],
      "working_days" => "2",
      "days_off" => "2",
      "weeks" => "2",
      "replace" => "false"
    }
  end

  def dates(%{"pattern" => "manual", "status" => status}, _, selected)
      when status in ["working", "closed"] do
    kind = if status == "working", do: :working, else: :closed
    {:ok, selected |> Enum.sort(Date) |> Enum.map(&{&1, kind})}
  end

  def dates(%{"pattern" => "weekly", "weekdays" => weekdays} = params, anchor, _)
      when is_list(weekdays) do
    chosen = Enum.reject(weekdays, &(&1 == ""))

    with true <- chosen != [] and Enum.all?(chosen, &(&1 in ~w(1 2 3 4 5 6 7))),
         {:ok, count} <- bounded_number(params["weeks"], 1..8) do
      days = Date.range(anchor, Date.add(anchor, count * 7 - 1))

      {:ok,
       Enum.map(days, fn day ->
         kind = if Integer.to_string(Date.day_of_week(day)) in chosen, do: :working, else: :closed
         {day, kind}
       end)}
    else
      _ -> {:error, :invalid_workdays}
    end
  end

  def dates(%{"pattern" => "cycle"} = params, anchor, _) do
    with {:ok, count} <- bounded_number(params["weeks"], 1..8),
         {:ok, working} <- bounded_number(params["working_days"], 1..56),
         {:ok, days_off} <- bounded_number(params["days_off"], 1..56) do
      days = Date.range(anchor, Date.add(anchor, count * 7 - 1))

      {:ok,
       days
       |> Enum.with_index()
       |> Enum.map(fn {day, offset} ->
         {day, if(rem(offset, working + days_off) < working, do: :working, else: :closed)}
       end)}
    end
  end

  def dates(_, _, _), do: {:error, :invalid_workdays}

  def valid_count?(raw, limit), do: match?({:ok, _}, bounded_number(raw, 1..limit))

  defp bounded_number(raw, range) when is_binary(raw) do
    with {number, ""} <- Integer.parse(raw),
         true <- number in range,
         do: {:ok, number},
         else: (_ -> {:error, :invalid_workdays})
  end

  defp bounded_number(_, _), do: {:error, :invalid_workdays}
end
