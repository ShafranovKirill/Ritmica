defmodule RitmicaWeb.LocationLinks do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:values, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:branch, :map, default: nil)
  attr(:include_map, :boolean, default: true)

  def booking_links(assigns) do
    ~H"""
    <% key = (@branch && @branch.id) || "new" %>
    <RitmicaWeb.Settings.section title={gettext("Социальные сети")} description={gettext("В шапке страницы записи появятся иконки только для заполненных ссылок.")}>
      <RitmicaWeb.Settings.row :for={{name, label, example, description} <- [
        {:instagram_url, "Instagram", "https://www.instagram.com/studio/", gettext("Ссылка на профиль локации.")},
        {:vk_url, gettext("ВКонтакте"), "https://vk.com/studio", gettext("Ссылка на страницу или сообщество.")},
        {:telegram_url, "Telegram", "https://t.me/studio", gettext("Ссылка на канал или чат.")}
      ]} :let={hint} id={"branch-#{name}-#{key}"} label={label} description={description}>
        <RitmicaWeb.AdminFields.field hide_label name={to_string(name)} type="url" label={label} placeholder={example} maxlength="2048"
          hint_id={hint} value={Map.get(@values, to_string(name), @branch && Map.get(@branch, name))} error={@errors[to_string(name)]} />
      </RitmicaWeb.Settings.row>
    </RitmicaWeb.Settings.section>
    <.booking_map_link :if={@include_map} values={@values} errors={@errors} branch={@branch} />
    """
  end

  attr(:values, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:branch, :map, default: nil)

  def booking_map_link(assigns) do
    ~H"""
    <RitmicaWeb.Settings.field id={"booking-yandex-#{@branch && @branch.id || "new"}"} name="yandex_url"
      type="url" label={gettext("Ссылка на Яндекс Карты")} placeholder="https://yandex.ru/maps/org/…" maxlength="2048"
      description={gettext("Добавляет кнопку Яндекс Карт в блок адреса.")}
      value={Map.get(@values, "yandex_url", @branch && Map.get(@branch, :yandex_url))} error={@errors["yandex_url"]} />
    """
  end
end
