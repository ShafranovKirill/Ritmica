defmodule Ritmica.Scheduling.BookingSeries do
  @moduledoc "Local calendar recurrence rules for individual bookings and reusable branch templates."

  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Scheduling.{BookingSeriesTemplate, Calendar}

  # The booking command accepts 104 visits, including the original.
  @max_repeats 103

  def templates(actor, org, branch_id) do
    Access.run(actor, org, :book, fn member ->
      with {:ok, _branch} <- Access.branch(member, branch_id) do
        {:ok,
         Repo.all(
           from(t in BookingSeriesTemplate,
             where: t.branch_id == ^branch_id,
             order_by: [t.name, t.id]
           )
         )}
      end
    end)
  end

  def save_template(actor, org, branch_id, form) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      with false <- Ritmica.Permissions.own_only?(member),
           {:ok, _branch} <- Access.branch(member, branch_id),
           {:ok, template} <- template_for_edit(branch_id, form["series_template"]),
           {:ok, frequency, interval} <- pattern(form) do
        template = %{template | organization_id: org, branch_id: branch_id}

        template
        |> BookingSeriesTemplate.changeset(%{
          name: form["series_name"],
          frequency: frequency,
          interval: interval
        })
        |> Repo.insert_or_update()
      else
        true -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp template_for_edit(_, id) when id in [nil, "", "new"], do: {:ok, %BookingSeriesTemplate{}}

  defp template_for_edit(branch_id, id) do
    with {:ok, id} <- Ecto.Type.cast(:id, id) do
      Access.found(
        Repo.one(
          from(t in BookingSeriesTemplate,
            where: t.branch_id == ^branch_id and t.id == ^id,
            lock: "FOR UPDATE"
          )
        )
      )
    else
      _ -> {:error, :not_found}
    end
  end

  def apply_template(form, templates) do
    case Enum.find(templates, &(to_string(&1.id) == form["series_template"])) do
      nil ->
        Map.merge(form, %{"series_name" => "", "series_frequency" => "day", "series_gap" => "0"})

      template ->
        Map.merge(form, %{
          "series_name" => template.name,
          "series_frequency" => template.frequency,
          "series_gap" => to_string(template.interval - 1)
        })
    end
  end

  def requests(branch, %{starts_at: original} = base, %{"series_enabled" => enabled} = form)
      when enabled in ["true", "on", true] do
    local = DateTime.shift_zone!(original, branch.time_zone)
    base_day = DateTime.to_date(local)

    with {:ok, frequency, interval} <- pattern(form),
         {:ok, first} <- parse_date(form["series_day"], base_day),
         true <- Date.compare(first, base_day) != :lt,
         {:ok, time} <- parse_time(form["series_time"], DateTime.to_time(local)),
         {:ok, ending} <- ending(form, first) do
      # An unchanged start is the original visit. Advance the pattern once to obtain the first repeat.
      first_index =
        if first == base_day && Time.compare(time, DateTime.to_time(local)) != :gt, do: 1, else: 0

      days =
        Stream.map(
          first_index..(first_index + @max_repeats),
          &advance(first, frequency, interval * &1)
        )

      with {:ok, dates} <- take_days(days, ending),
           {:ok, starts} <- starts(branch, dates, time) do
        {:ok, [base | Enum.map(starts, &Map.put(base, :starts_at, &1))]}
      end
    else
      _ -> {:error, :invalid_series}
    end
  end

  def requests(_branch, base, _form), do: {:ok, [base]}

  defp pattern(form) do
    with frequency when frequency in ["day", "week", "month"] <- form["series_frequency"] || "day",
         {:ok, gap} <- number(form["series_gap"] || "0", 0..364) do
      {:ok, frequency, gap + 1}
    else
      _ -> {:error, :invalid_series}
    end
  end

  defp ending(%{"series_end" => "date"} = form, first) do
    with {:ok, day} <- parse_date(form["series_until"], nil),
         true <- Date.compare(day, first) != :lt,
         do: {:ok, {:date, day}}
  end

  defp ending(form, _) do
    with {:ok, count} <- number(form["series_count"] || "1", 1..@max_repeats),
         do: {:ok, {:count, count}}
  end

  defp advance(day, "day", interval), do: Date.add(day, interval)
  defp advance(day, "week", interval), do: Date.add(day, interval * 7)
  defp advance(day, "month", interval), do: Date.shift(day, month: interval)

  defp take_days(days, {:count, count}), do: {:ok, Enum.take(days, count)}

  defp take_days(days, {:date, last}) do
    dates = Enum.take_while(days, &(Date.compare(&1, last) != :gt))
    if length(dates) in 1..@max_repeats, do: {:ok, dates}, else: {:error, :invalid_series}
  end

  defp starts(branch, dates, time) do
    results =
      Enum.map(dates, fn date ->
        candidates =
          if date.year in 1900..9999, do: Calendar.local_times(date, time, branch), else: []

        {date, candidates}
      end)

    case for({date, candidates} <- results, length(candidates) != 1, do: date) do
      [] -> {:ok, for({_, [start]} <- results, do: start)}
      ambiguous -> {:error, {:ambiguous_or_missing_local_time, ambiguous}}
    end
  end

  defp parse_date(value, default) when value in [nil, ""] and not is_nil(default),
    do: {:ok, default}

  defp parse_date(value, _) when is_binary(value), do: Date.from_iso8601(value)
  defp parse_date(_, _), do: :error
  defp parse_time(value, default) when value in [nil, ""], do: {:ok, default}
  defp parse_time(<<time::binary-size(5)>>, _), do: Time.from_iso8601(time <> ":00")
  defp parse_time(_, _), do: :error

  defp number(value, range) do
    with {:ok, n} when is_integer(n) <- Ecto.Type.cast(:integer, value),
         true <- n in range,
         do: {:ok, n}
  end
end
