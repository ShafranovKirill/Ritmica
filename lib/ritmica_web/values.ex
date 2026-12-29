defmodule RitmicaWeb.Values do
  @moduledoc "Workplace display and form values. Callers supply only visible data."
  use Gettext, backend: Ritmica.Gettext

  def staff_position(person), do: Map.get(person, :position) || Map.get(person, :specialization)

  def local(time, zone, format \\ "%d.%m.%Y %H:%M"),
    do: time |> DateTime.shift_zone!(zone) |> Calendar.strftime(format)

  def local_stamp(iso, zone) do
    case DateTime.from_iso8601(iso) do
      {:ok, date, _} ->
        local(date, zone)

      # Older audit entries store UTC timestamps without an offset.
      {:error, :missing_offset} ->
        iso |> NaiveDateTime.from_iso8601!() |> DateTime.from_naive!("Etc/UTC") |> local(zone)

      _ ->
        "—"
    end
  end

  def date_label(%Date{} = day), do: Calendar.strftime(day, "%d.%m.%Y")

  def date_label(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, day} -> date_label(day)
      _ -> nil
    end
  end

  def date_label(nil), do: nil

  def date_range(day, day), do: date_label(day)
  def date_range(first, last), do: "#{date_label(first)} – #{date_label(last)}"

  def decimal(minor, separator \\ ".") do
    sign = if minor < 0, do: "-", else: ""

    sign <>
      to_string(div(abs(minor), 100)) <>
      separator <> String.pad_leading(to_string(rem(abs(minor), 100)), 2, "0")
  end

  def signed(value) when value > 0, do: "+" <> to_string(value)
  def signed(value) when value < 0, do: "−" <> to_string(abs(value))
  def signed(0), do: "0"
  def signed_amount(value, currency) when value > 0, do: "+" <> booking_price(value, currency)
  def signed_amount(value, currency), do: booking_price(value, currency)

  def phone(nil), do: nil
  def phone(value), do: String.trim(value)

  def plural(n, [one, few, many]) do
    cond do
      rem(abs(n), 100) in 11..14 -> many
      rem(abs(n), 10) == 1 -> one
      rem(abs(n), 10) in 2..4 -> few
      true -> many
    end
  end

  def initials(name) do
    name
    |> String.split()
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
  end

  def duration(n) when n < 60, do: gettext("%{minutes} мин", minutes: n)
  def duration(n) when rem(n, 60) == 0, do: gettext("%{hours} ч", hours: div(n, 60))

  def duration(n),
    do: gettext("%{hours} ч %{minutes} мин", hours: div(n, 60), minutes: rem(n, 60))

  def currency_unit("RUB"), do: "₽"
  def currency_unit(code), do: code

  def booking_price(minor, currency) when minor < 0, do: "−" <> booking_price(-minor, currency)

  def booking_price(minor, currency) do
    rubles =
      minor
      |> div(100)
      |> Integer.to_string()
      |> String.replace(~r/\B(?=(\d{3})+(?!\d))/, " ")

    cents = rem(minor, 100)
    fraction = if cents == 0, do: "", else: "," <> String.pad_leading(to_string(cents), 2, "0")
    unit = currency_unit(currency)
    rubles <> fraction <> " " <> unit
  end

  def amount_minor(value) when is_binary(value) and byte_size(value) <= 14, do: parse(value, 10)
  def amount_minor(_), do: nil

  def catalog_minor(value) when is_binary(value) and byte_size(value) <= 22, do: parse(value, 22)
  def catalog_minor(_), do: nil

  defp parse(value, limit) do
    case Regex.run(~r/\A(\d+)(?:[.,](\d{1,2}))?\z/, String.trim(value)) do
      [_, whole, cents] when byte_size(whole) <= limit ->
        String.to_integer(whole) * 100 + String.to_integer(String.pad_trailing(cents, 2, "0"))

      [_, whole] when byte_size(whole) <= limit ->
        String.to_integer(whole) * 100

      _ ->
        nil
    end
  end
end
