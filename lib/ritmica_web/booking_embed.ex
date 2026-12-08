defmodule RitmicaWeb.BookingEmbed do
  @moduledoc false

  alias Ritmica.Publication
  alias RitmicaWeb.PublicPage

  defp embed_labels(placement, content) do
    if PublicPage.locale(placement["language"], content) == "en",
      do: {"Book now", "Online booking", "Open the booking form", "Close"},
      else: {"Записаться", "Онлайн-запись", "Открыть форму записи", "Закрыть"}
  end

  def code(
        url,
        mode,
        placement,
        content,
        form_id,
        assets \\ Publication.base_url() <> "/work-assets"
      )

  def code(url, "button", placement, content, _, _) do
    {label, _, _, _} = embed_labels(placement, content)
    ~s|<a href="#{escape(url)}">#{label}</a>|
  end

  def code(url, mode, placement, content, form_id, assets) do
    {label, title, direct, close} = embed_labels(placement, content)
    separator = if String.contains?(url, "?"), do: "&", else: "?"
    source = escape(url <> separator <> "embed=" <> mode)
    frame = ~s|<iframe src="#{source}" title="#{title}" width="100%" height="720"></iframe>|
    fallback = ~s|<a href="#{escape(url)}">#{direct}</a>|
    assets = escape(assets)
    style = ~s|<link rel="stylesheet" href="#{assets}/booking-embed.css">|
    script = ~s|<script src="#{assets}/booking-embed.js" defer></script>|

    if mode == "modal" do
      corner =
        if placement["corner"] in ~w(top-left top-right bottom-left bottom-right),
          do: placement["corner"],
          else: "bottom-right"

      panel = if placement["panel"] == "left", do: "left", else: "right"
      trigger = if placement["trigger"] == "custom", do: "custom", else: "floating"
      motion = if placement["motion"] == "on", do: "on", else: "off"
      color = PublicPage.color(content["theme"]["color"])
      ink = PublicPage.accent_ink(color)
      theme = if content["theme"]["palette"] == "dark", do: "dark", else: "light"

      key =
        "#{form_id}-" <>
          Base.url_encode64(binary_part(:crypto.hash(:sha256, url), 0, 6), padding: false)

      ~s|#{style}<div data-ritmica-booking="#{key}" data-ritmica-style="#{trigger}" data-ritmica-corner="#{corner}" data-ritmica-panel="#{panel}" data-ritmica-motion="#{motion}" data-ritmica-theme="#{theme}" style="--ritmica-button:#{color};--ritmica-ink:#{ink}"><button type="button" aria-haspopup="dialog" data-ritmica-open="#{key}">#{label}</button><dialog aria-label="#{title}"><form method="dialog"><button autofocus>#{close}</button></form>#{frame}</dialog>#{fallback}</div>#{script}|
    else
      style <>
        String.replace_prefix(frame, "<iframe", "<iframe data-ritmica-inline") <>
        fallback <> script
    end
  end

  defp escape(value), do: value |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
