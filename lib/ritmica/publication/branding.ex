defmodule Ritmica.Publication.Branding do
  use Gettext, backend: Ritmica.Gettext
  @moduledoc false

  @text_limits %{"name" => 100, "description" => 500}
  alias Ritmica.Publication.ContactLinks
  @colors ~w(button_color selection_color background_color)

  def validate(theme, previous) do
    case errors(theme, previous) do
      errors when map_size(errors) == 0 -> :ok
      errors -> {:error, {:invalid_branding, errors}}
    end
  end

  defp errors(theme, previous) do
    keys = Map.keys(@text_limits) ++ ContactLinks.keys() ++ @colors

    for key <- keys,
        theme[key] != previous[key],
        message = error(key, theme[key]),
        into: %{},
        do: {key, message}
  end

  def review(theme, previous) do
    legacy = for key <- Map.keys(@text_limits), text_error(key, previous[key]), do: key
    {errors(theme, previous), legacy}
  end

  defp error(_, value) when value in [nil, ""], do: nil
  defp error(key, value) when is_map_key(@text_limits, key), do: text_error(key, value)

  defp error(key, value) when key in @colors do
    unless is_binary(value) and Regex.match?(~r/\A#[0-9a-f]{6}\z/i, value),
      do: gettext("Введите цвет в формате #RRGGBB.")
  end

  defp error(key, value) do
    unless ContactLinks.contact_href(key, value) do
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
end
