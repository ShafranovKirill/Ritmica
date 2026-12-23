defmodule Ritmica.Publication.PathMessages do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  def error_message(:booking_catalog_empty),
    do: gettext("Нет доступных услуг. Проверьте каталог и доступ сотрудников к онлайн-записи.")

  def error_message(:booking_group_catalog_empty),
    do: gettext("Опубликуйте услуги и специалистов для локаций этой формы.")

  def error_message(:booking_phone_contact_required),
    do: gettext("Укажите публичный телефон в разделе «Главная и контакты».")

  def error_message(:group_module_required), do: gettext("Подключите модуль «Групповые занятия».")

  def error_message(:booking_login_unavailable),
    do:
      gettext(
        "Для обязательного подтверждения подключите доступный способ входа по телефону или VK ID."
      )

  def error_message(:booking_email_unavailable),
    do: gettext("Для обязательного email настройте отправку писем.")

  def error_message(:booking_pass_module_required),
    do: gettext("Подключите модуль «Абонементы и сертификаты».")

  def error_message(:booking_pass_login_required),
    do: gettext("Включите доступный вход для записи по абонементу.")

  def error_message(:booking_payment_unavailable),
    do: gettext("Для услуги с обязательной предоплатой нужен действующий платёжный магазин.")

  def error_message(_), do: nil

  def release_error,
    do:
      gettext(
        "Проверьте фиксированный предвыбор, категории и целевые ссылки. Для каждого ограничения нужно доступное предложение."
      )
end
