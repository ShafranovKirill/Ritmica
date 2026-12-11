defmodule RitmicaWeb.TimeZoneField do
  @moduledoc false
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  @impl true
  def mount(socket), do: {:ok, assign(socket, all?: false, instant: DateTime.utc_now())}

  @impl true
  def handle_event("show-all", _, socket), do: {:noreply, assign(socket, all?: true)}

  @impl true
  def render(assigns) do
    value = if assigns.value in [nil, ""], do: "Europe/Moscow", else: assigns.value

    assigns =
      assign(assigns, value: value, options: options(value, assigns.all?, assigns.instant))

    ~H"""
    <div id={@id} class="studio-time-zone">
      <RitmicaWeb.AdminFields.field id={@id <> "-select"} type="select" name="time_zone" label={gettext("Часовой пояс")}
        value={@value} options={@options} error={@error} />
      <SaladUI.Button.button variant="outline" :if={!@all?} type="button" class="work-button work-outline" phx-click="show-all" phx-target={@myself}>{gettext("Все часовые пояса")}</SaladUI.Button.button>
    </div>
    """
  end

  defp options(value, all?, instant) do
    cities = %{
      "Pacific/Pago_Pago" => gettext("Паго-Паго"),
      "Pacific/Honolulu" => gettext("Гонолулу"),
      "America/Anchorage" => gettext("Анкоридж"),
      "America/Los_Angeles" => gettext("Лос-Анджелес"),
      "America/Denver" => gettext("Денвер"),
      "America/Chicago" => gettext("Чикаго"),
      "America/New_York" => gettext("Нью-Йорк"),
      "America/Santiago" => gettext("Сантьяго"),
      "America/Sao_Paulo" => gettext("Сан-Паулу"),
      "Atlantic/Azores" => gettext("Азорские острова"),
      "UTC" => "UTC",
      "Europe/London" => gettext("Лондон"),
      "Europe/Berlin" => gettext("Берлин"),
      "Europe/Kaliningrad" => gettext("Калининград"),
      "Europe/Moscow" => gettext("Москва"),
      "Europe/Samara" => gettext("Самара"),
      "Asia/Yekaterinburg" => gettext("Екатеринбург"),
      "Asia/Kolkata" => gettext("Калькутта"),
      "Asia/Kathmandu" => gettext("Катманду"),
      "Asia/Omsk" => gettext("Омск"),
      "Asia/Krasnoyarsk" => gettext("Красноярск"),
      "Asia/Irkutsk" => gettext("Иркутск"),
      "Asia/Yakutsk" => gettext("Якутск"),
      "Asia/Vladivostok" => gettext("Владивосток"),
      "Asia/Magadan" => gettext("Магадан"),
      "Asia/Kamchatka" => gettext("Камчатка"),
      "Pacific/Tongatapu" => gettext("Тонгатапу"),
      "Pacific/Kiritimati" => gettext("Киритимати")
    }

    zones = if all?, do: Tzdata.zone_list(), else: Map.keys(cities)

    rows =
      for zone <- Enum.uniq([value | zones]),
          {:ok, local} <- [DateTime.shift_zone(instant, zone)] do
        offset = local.utc_offset + local.std_offset
        city = Map.get_lazy(cities, zone, fn -> String.replace(zone, "_", " ") end)
        {hours, minutes} = String.split_at(Calendar.strftime(local, "%z"), 3)
        gmt = "GMT#{hours}:#{minutes}"
        label = if String.starts_with?(zone, "Etc/GMT"), do: gmt, else: "#{gmt} (#{city})"
        {offset, {label, zone}}
      end

    rows = if all?, do: rows, else: rows ++ missing_offsets(rows)
    rows |> Enum.sort() |> Enum.map(&elem(&1, 1))
  end

  defp missing_offsets(rows) do
    offsets = MapSet.new(rows, &elem(&1, 0))

    for hour <- -12..14, not MapSet.member?(offsets, hour * 3600) do
      # In IANA's Etc/GMT identifiers the sign is opposite to the UTC offset.
      zone = "Etc/GMT#{if hour < 0, do: "+", else: "-"}#{abs(hour)}"
      hours = String.pad_leading(Integer.to_string(abs(hour)), 2, "0")
      {hour * 3600, {"GMT#{if hour < 0, do: "-", else: "+"}#{hours}:00", zone}}
    end
  end
end
