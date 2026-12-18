defmodule Ritmica.Organizations.LocationDetails do
  @moduledoc "Map links and weekly opening hours shared by booking, location forms and the journal."

  def map_provider(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", userinfo: nil, port: 443, host: host, path: path}} ->
        cond do
          host in ~w(yandex.ru yandex.com ya.ru) and String.starts_with?(path || "", "/maps/") ->
            :yandex

          host in ~w(www.google.com google.com) and String.starts_with?(path || "", "/maps") ->
            :google

          host in ~w(maps.google.com maps.app.goo.gl) ->
            :google

          host in ~w(2gis.ru 2gis.com go.2gis.com) ->
            :two_gis

          true ->
            nil
        end

      _ ->
        nil
    end
  end

  def map_provider(_), do: nil

  @weekdays ~w(1 2 3 4 5 6 7)
  @default_hours %{"from" => "09:00", "to" => "21:00", "days" => @weekdays}

  def opening_hours(nil), do: expand_hours(@default_hours)
  def opening_hours(%{opening_hours: nil}), do: expand_hours(@default_hours)
  def opening_hours(%{opening_hours: %{"days" => _} = legacy}), do: expand_hours(legacy)
  def opening_hours(%{opening_hours: week}), do: week

  defp expand_hours(%{"days" => days, "from" => from, "to" => to}) do
    Map.new(@weekdays, fn day ->
      {day, %{"enabled" => to_string(day in days), "from" => from, "to" => to}}
    end)
  end

  def hours_on(branch, date) do
    day = opening_hours(branch)[to_string(Date.day_of_week(date))]
    if day["enabled"] == "true", do: day
  end

  def window_bounds(branch, day) do
    if hours = hours_on(branch, day) do
      {NaiveDateTime.from_iso8601!("#{day}T#{hours["from"]}:00"),
       NaiveDateTime.from_iso8601!("#{day}T#{hours["to"]}:00")}
    end
  end

  def default_window(branch, date) do
    %{"from" => from, "to" => to} = hours_on(branch, date) || @default_hours
    {:ok, time} = Time.from_iso8601(from <> ":00")
    next_hour = Time.add(time, 60, :minute) |> Calendar.strftime("%H:%M")
    {from, if(next_hour > from, do: min(next_hour, to), else: to)}
  end

  # Older undo receipts and open forms may still contain a single shared interval.
  def valid_hours?(%{"from" => from, "to" => to, "days" => days}) do
    is_list(days) and Enum.all?(days, &(&1 in @weekdays)) and valid_interval?(from, to)
  end

  def valid_hours?(week) when is_map(week) do
    Enum.sort(Map.keys(week)) == @weekdays and Enum.all?(Map.values(week), &valid_day?/1)
  end

  def valid_hours?(_), do: false

  defp valid_day?(%{"enabled" => "false"}), do: true

  defp valid_day?(%{"enabled" => "true", "from" => from, "to" => to}),
    do: valid_interval?(from, to)

  defp valid_day?(_), do: false

  def valid_interval?(from, to) do
    clock = ~r/\A(?:[01][0-9]|2[0-3]):[0-5][0-9]\z/

    is_binary(from) and is_binary(to) and Regex.match?(clock, from) and Regex.match?(clock, to) and
      from < to
  end
end
