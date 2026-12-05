defmodule Ritmica.Publication.Branding do
  use Gettext, backend: Ritmica.Gettext
  @moduledoc false

  @text_limits %{"name" => 100, "description" => 500}
  @contacts ~w(phone website email)
  @colors ~w(button_color selection_color background_color)

  def validate(theme, previous) do
    case errors(theme, previous) do
      errors when map_size(errors) == 0 -> :ok
      errors -> {:error, {:invalid_branding, errors}}
    end
  end

  def errors(theme, previous) do
    keys = Map.keys(@text_limits) ++ @contacts ++ @colors

    for key <- keys,
        theme[key] != previous[key],
        message = error(key, theme[key]),
        into: %{},
        do: {key, message}
  end

  def legacy_text?(key, value), do: not is_nil(text_error(key, value))

  def contact_links(theme) do
    for key <- @contacts, value = theme[key], href = contact_href(key, value), do: {value, href}
  end

  def phone_href(value) when is_binary(value) do
    number = String.replace(value, ~r/[ ().-]/, "")

    if byte_size(value) <= 64 and Regex.match?(~r/\A\+?[0-9]{5,15}\z/, number),
      do: "tel:" <> number
  end

  def phone_href(_), do: nil

  defp error(_, value) when value in [nil, ""], do: nil
  defp error(key, value) when is_map_key(@text_limits, key), do: text_error(key, value)

  defp error(key, value) when key in @colors do
    unless is_binary(value) and Regex.match?(~r/\A#[0-9a-f]{6}\z/i, value),
      do: gettext("Введите цвет в формате #RRGGBB.")
  end

  defp error(key, value) do
    unless contact_href(key, value) do
      case key do
        "phone" -> gettext("Введите телефон, например +7 900 000-00-00.")
        "website" -> gettext("Введите адрес сайта с https://.")
        "email" -> gettext("Введите email, например studio@example.com.")
      end
    end
  end

  defp text_error(key, value) do
    limit = Map.fetch!(@text_limits, key)

    if value != nil and (!is_binary(value) or String.length(value) > limit),
      do: gettext("Максимум %{limit} знаков.", limit: limit)
  end

  defp contact_href("phone", value), do: phone_href(value)

  defp contact_href("website", value) when is_binary(value) and byte_size(value) <= 2_048 do
    with true <- Ritmica.Publication.PublishedForm.safe_url?(value),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil}} when host not in [nil, ""] <-
           URI.new(value) do
      value
    else
      _ -> nil
    end
  end

  defp contact_href("email", value) when is_binary(value) and byte_size(value) <= 254 do
    if Regex.match?(~r/\A[\w.!#$%&'*+\/=^_\x60{|}~-]+@[\w-]+(?:\.[\w-]+)+\z/u, value) do
      "mailto:" <> URI.encode(value, &(URI.char_unreserved?(&1) or &1 == ?@))
    end
  end

  defp contact_href(_, _), do: nil
end
