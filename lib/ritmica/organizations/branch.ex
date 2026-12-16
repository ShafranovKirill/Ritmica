defmodule Ritmica.Organizations.Branch do
  use Ecto.Schema
  import Ecto.Changeset

  schema "branches" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:time_zone, :string)
    field(:address, :string)
    field(:booking_visible, :boolean, load_in_query: false)
    field(:media, {:array, :map}, load_in_query: false)
    field(:landmarks, :string, load_in_query: false)
    field(:directions, :string, load_in_query: false)
    field(:map_url, :string, load_in_query: false)
    field(:phone, :string)
    field(:logo_data, :string, load_in_query: false)
    field(:description, :string, load_in_query: false)
    field(:schedule_mode, Ecto.Enum, values: [:master, :pro], virtual: true)
    field(:opening_hours, :map, load_in_query: false)
    field(:active_space_count, :integer, virtual: true, default: 0)
    field(:spaces_creation_key, :string, load_in_query: false)
    field(:spaces_creation_fingerprint, :binary, load_in_query: false)
    field(:default, :boolean, default: false)
    field(:booking_step_minutes, :integer, default: 15)
    field(:booking_horizon_days, :integer, default: 60)
    field(:booking_notice_minutes, :integer, default: 0)
    field(:cancellation_notice_minutes, :integer, default: 0)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(branch, attrs) do
    fields = [
      :booking_step_minutes,
      :booking_horizon_days,
      :booking_notice_minutes,
      :cancellation_notice_minutes
    ]

    branch
    |> cast(attrs, [
      :name,
      :time_zone,
      :address,
      :media,
      :booking_visible,
      :landmarks,
      :directions,
      :map_url,
      :phone,
      :logo_data,
      :description,
      :opening_hours | fields
    ])
    |> Ritmica.Customers.Phone.normalize_change()
    |> Ritmica.Catalog.Gallery.prepare(:media)
    |> validate_length(:landmarks, max: 2000)
    |> validate_length(:directions, max: 4000)
    |> validate_change(:map_url, fn _, url ->
      if map_provider(url), do: [], else: [map_url: "unsupported map link"]
    end)
    |> validate_length(:description, max: 30_000)
    |> validate_change(:logo_data, fn :logo_data, image ->
      if Ritmica.Catalog.Photo.valid_data_url?(image), do: [], else: [logo_data: "is invalid"]
    end)
    |> validate_change(:opening_hours, fn _, hours ->
      if valid_hours?(hours), do: [], else: [opening_hours: "invalid opening hours"]
    end)
    |> validate_required(fields)
    |> validate_number(:booking_step_minutes, greater_than: 0, less_than_or_equal_to: 1440)
    |> validate_number(:booking_horizon_days,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> validate_number(:booking_notice_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> validate_number(:cancellation_notice_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :time_zone])
    |> validate_length(:name, max: 160)
    |> validate_length(:address, max: 255)
    |> validate_change(:time_zone, fn :time_zone, zone ->
      case DateTime.now(zone) do
        {:ok, _} -> []
        {:error, _} -> [time_zone: "must be an IANA time zone"]
      end
    end)
  end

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

  def visible_for_booking(query) do
    import Ecto.Query

    from(b in query,
      where: fragment("coalesce((to_jsonb(?) ->> 'booking_visible')::boolean,true)", b)
    )
  end

  @weekdays ~w(1 2 3 4 5 6 7)
  @default_hours %{"from" => "09:00", "to" => "21:00", "days" => @weekdays}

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
  defp valid_hours?(%{"from" => from, "to" => to, "days" => days}) do
    is_list(days) and Enum.all?(days, &(&1 in @weekdays)) and valid_interval?(from, to)
  end

  defp valid_hours?(week) when is_map(week) do
    Enum.sort(Map.keys(week)) == @weekdays and Enum.all?(Map.values(week), &valid_day?/1)
  end

  defp valid_hours?(_), do: false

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
