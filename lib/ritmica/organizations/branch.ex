defmodule Ritmica.Organizations.Branch do
  use Ecto.Schema
  import Ecto.Changeset
  alias Ritmica.Organizations.LocationDetails

  schema "branches" do
    field(:organization_id, :id)
    field(:translations, :map, load_in_query: false)
    field(:name, :string)
    field(:time_zone, :string)
    field(:address, :string)
    field(:booking_visible, :boolean, load_in_query: false)
    field(:media, {:array, :map}, load_in_query: false)
    field(:landmarks, :string, load_in_query: false)
    field(:directions, :string, load_in_query: false)
    field(:map_point, :map, load_in_query: false)
    field(:has_map_preview, :boolean, virtual: true, default: false)
    field(:can_edit_works, :boolean, virtual: true, default: false)
    field(:works, :map, load_in_query: false, redact: true)
    field(:map_url, :string, load_in_query: false)
    field(:instagram_url, :string, load_in_query: false)
    field(:vk_url, :string, load_in_query: false)
    field(:telegram_url, :string, load_in_query: false)
    field(:yandex_url, :string, load_in_query: false)
    field(:phone, :string)
    field(:logo_data, :string, load_in_query: false)
    field(:description, :string, load_in_query: false)
    field(:schedule_mode, Ecto.Enum, values: [:master, :pro], virtual: true)
    field(:opening_hours, :map, load_in_query: false)
    field(:journal_windows_installed, :boolean, virtual: true)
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
    |> Ritmica.TextValidation.cast_text(
      attrs,
      [
        :name,
        :time_zone,
        :address,
        :media,
        :booking_visible,
        :landmarks,
        :directions,
        :map_point,
        :map_url,
        :instagram_url,
        :vk_url,
        :telegram_url,
        :yandex_url,
        :phone,
        :logo_data,
        :description,
        :opening_hours | fields
      ],
      name: 160,
      address: 255,
      instagram_url: 2048,
      vk_url: 2048,
      telegram_url: 2048,
      yandex_url: 2048,
      landmarks: 2000,
      directions: 4000,
      description: 30000
    )
    |> validate_links()
    |> normalize_point()
    |> Ritmica.Phone.normalize_change()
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
      if LocationDetails.valid_hours?(hours),
        do: [],
        else: [opening_hours: "invalid opening hours"]
    end)
    |> Ritmica.BookingText.cast(attrs,
      name: 160,
      address: 255,
      landmarks: 2000,
      directions: 4000,
      description: 30000
    )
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
    |> update_change(:name, &Ritmica.TextValidation.trim/1)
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

  @networks [
    instagram_url: ~w(instagram.com www.instagram.com),
    vk_url: ~w(vk.com www.vk.com m.vk.com vk.ru m.vk.ru www.vk.ru),
    telegram_url: ~w(t.me telegram.me www.t.me),
    yandex_url: ~w(yandex.ru yandex.com ya.ru yandex.kz yandex.by yandex.uz)
  ]

  defp validate_links(changeset) do
    Enum.reduce(@networks, changeset, fn {field, hosts}, cs ->
      cs
      |> update_change(field, &Ritmica.TextValidation.trim/1)
      |> validate_change(field, fn _, url ->
        with true <- byte_size(url) <= 2048,
             {:ok, %URI{scheme: "https", host: host, port: 443, userinfo: nil, path: path}} <-
               URI.new(url),
             true <- host in hosts and path not in [nil, "/"],
             true <-
               field != :yandex_url or
                 String.starts_with?(path, ["/maps/", "/profile/", "/sprav/"]) do
          []
        else
          _ -> [{field, "invalid social link"}]
        end
      end)
    end)
  end

  defp normalize_point(cs) do
    address = get_field(cs, :address)
    point = get_field(cs, :map_point)

    cs =
      if changed?(cs, :address) and not changed?(cs, :map_url),
        do: put_change(cs, :map_url, nil),
        else: cs

    with %{"address" => ^address, "confirmed" => yes, "lat" => lat, "lon" => lon}
         when is_binary(address) and yes in [true, "true", "on"] <- point,
         {:ok, y} when y >= -85.051129 and y <= 85.051129 <- Ecto.Type.cast(:float, lat),
         {:ok, x} when x >= -180 and x <= 180 <- Ecto.Type.cast(:float, lon) do
      source = if point["source"] == "dadata", do: "dadata", else: "manual"

      put_change(cs, :map_point, %{
        "address" => address,
        "confirmed" => true,
        "source" => source,
        "lat" => y,
        "lon" => x
      })
    else
      _ -> put_change(cs, :map_point, nil)
    end
  end

  def visible_for_booking(query) do
    import Ecto.Query

    from(b in query,
      where: fragment("coalesce((to_jsonb(?) ->> 'booking_visible')::boolean,true)", b)
    )
  end

  defdelegate map_provider(url), to: LocationDetails
  defdelegate opening_hours(branch), to: LocationDetails
  defdelegate hours_on(branch, date), to: LocationDetails
  defdelegate window_bounds(branch, day), to: LocationDetails
  defdelegate default_window(branch, date), to: LocationDetails
  defdelegate valid_interval?(from, to), to: LocationDetails
end
