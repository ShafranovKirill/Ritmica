defmodule Ritmica.Publication.Branding do
  use Gettext, backend: Ritmica.Gettext
  @moduledoc false

  @text_limits %{"name" => 100, "description" => 500}
  alias Ritmica.Publication.ContactLinks
  @burgundy "#48010C"
  @colors ~w(button_color selection_color background_color icon_color gradient_color)
  @performers ~w(Специалисты Тренеры Врачи Мастера Стилисты Преподаватели Инструкторы Нотариусы Солярии Места Залы Боксы/Посты)
  @services ~w(Услуги Тренировки Занятия Мероприятия Курсы) ++ ["Индивидуальные занятия"]
  def headings, do: %{"performers" => @performers, "services" => @services}

  @doc "Цвет образца для редактора и публичной страницы. Не читает настройки компании."
  @spec default_color(String.t()) :: String.t()
  def default_color("gradient_color"), do: "#78273B"
  def default_color(_), do: @burgundy

  @doc """
  Возвращает цвета полей редактора из переданной темы. Пустая тема сбрасывает
  цвета и выключает градиент. Не проверяет права и не сохраняет изменения.
  """
  @spec page_colors(%{optional(String.t()) => term()}) :: %{required(String.t()) => String.t()}
  def page_colors(theme) do
    %{
      "button_color" => theme["button_color"] || @burgundy,
      "icon_color" => theme["icon_color"] || @burgundy,
      "gradient_color" => theme["gradient_color"] || ""
    }
  end

  def ink(theme) do
    first = if theme["button_color"] in [nil, ""], do: @burgundy, else: theme["button_color"]
    last = if theme["gradient_color"] in [nil, ""], do: first, else: theme["gradient_color"]

    if Enum.all?([first, last], &(is_binary(&1) and Regex.match?(~r/\A#[a-f0-9]{6}\z/i, &1))) do
      channels = Enum.zip(rgb(first), rgb(last))

      luminance = fn t ->
        channels |> Enum.map(fn {a, b} -> a + (b - a) * t end) |> luminance()
      end

      # sRGB luminance is convex along a linear RGB segment.
      cond do
        max(luminance.(0), luminance.(1)) <= 1.05 / 4.5 - 0.05 -> "#ffffff"
        minimum(luminance, 0, 1, 48) >= 0.175 -> "#000000"
        true -> nil
      end
    end
  end

  defp luminance(channels) do
    Enum.zip_with(channels, [0.2126, 0.7152, 0.0722], fn value, weight ->
      c = value / 255
      weight * if(c <= 0.04045, do: c / 12.92, else: :math.pow((c + 0.055) / 1.055, 2.4))
    end)
    |> Enum.sum()
  end

  defp rgb("#" <> hex),
    do: for(<<channel::binary-size(2) <- hex>>, do: String.to_integer(channel, 16))

  defp minimum(f, a, b, 0), do: min(f.(a), f.(b))

  defp minimum(f, a, b, n) do
    x = (2 * a + b) / 3
    y = (a + 2 * b) / 3
    if f.(x) < f.(y), do: minimum(f, a, y, n - 1), else: minimum(f, x, b, n - 1)
  end

  def validate(theme, previous) do
    case errors(theme, previous) do
      errors when map_size(errors) == 0 -> :ok
      errors -> {:error, {:invalid_branding, errors}}
    end
  end

  defp errors(theme, previous) do
    keys = Map.keys(@text_limits) ++ ContactLinks.keys() ++ @colors

    errors =
      for key <- keys,
          theme[key] != previous[key],
          message = error(key, theme[key]),
          into: %{},
          do: {key, message}

    errors =
      Enum.reduce(headings(), errors, fn {key, list}, acc ->
        if is_nil(theme[key]) or theme[key] in list,
          do: acc,
          else: Map.put(acc, key, gettext("Выберите название из списка."))
      end)

    if theme["gradient_color"] not in [nil, ""] and is_nil(ink(theme)) do
      Map.put_new(
        errors,
        "gradient_color",
        gettext(
          "Текст не читается на всём переходе. Выберите два более тёмных или два более светлых цвета."
        )
      )
    else
      errors
    end
  end

  def review(theme, previous) do
    legacy = for key <- Map.keys(@text_limits), text_error(key, previous[key]), do: key
    {errors(theme, previous), legacy}
  end

  defp error(_, value) when value in [nil, ""], do: nil
  defp error(key, value) when is_map_key(@text_limits, key), do: text_error(key, value)

  defp error("icon_color", value) do
    case error("button_color", value) do
      nil ->
        if luminance(rgb(value)) > 1.05 / 3 - 0.05,
          do: gettext("Выберите более тёмный цвет иконок для белого фона.")

      message ->
        message
    end
  end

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
