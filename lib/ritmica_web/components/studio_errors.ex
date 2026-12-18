defmodule RitmicaWeb.StudioErrors do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  def error_message(:dependent_services),
    do: gettext("Сначала перенесите общие услуги и услуги других локаций в другую категорию.")

  def error_message(:dependent_assignments),
    do:
      gettext(
        "Проверьте назначения исполнителей, пространства и типы продуктов в других локациях."
      )

  def error_message(:local_category),
    do: gettext("Сначала сделайте категорию общей или выберите общую категорию.")

  def error_message(:shared_terms),
    do:
      gettext(
        "Для общей услуги нужна одна цена в рублях и одинаковая длительность у всех исполнителей."
      )

  def error_message(:legacy_catalog),
    do: gettext("Сначала согласуйте расхождения прежнего каталога.")

  def error_message(:stale_editor),
    do: gettext("Данные изменились. Обновите страницу и проверьте изменения перед сохранением.")

  def error_message(:review_assignments),
    do: gettext("Назначения или записи изменились. Проверьте их перед подтверждением.")

  def error_message(:block_disabled), do: gettext("Модуль отключён.")
  def error_message(:forbidden), do: gettext("Нет доступа к разделу или операции.")
  def error_message(:not_found), do: gettext("Выбранный объект недоступен.")

  def error_message(:weak_password),
    do: gettext("Начальный пароль должен содержать минимум 12 символов.")

  def error_message(:invalid_code), do: gettext("Проверьте код или запросите новый.")
  def error_message(:rate_limited), do: gettext("Повторите запрос позже.")

  def error_message(:strong_confirmation_required),
    do: gettext("Для снятия смены нужен код из письма.")

  def error_message(:invalid_branch_grants), do: gettext("Выберите локации для этой роли.")

  def error_message(:performer_already_invited),
    do: gettext("Для этой карточки уже есть действующее приглашение.")

  def error_message(:performer_already_linked),
    do: gettext("У этого исполнителя уже связан другой аккаунт.")

  def error_message(:already_member), do: gettext("У получателя уже есть доступ.")
  def error_message(:invalid_email), do: gettext("Введите адрес в формате name@example.com.")

  def error_message(:cross_branch_reservation),
    do: gettext("В расчёт входит бронь из локации вне ваших полномочий.")

  def error_message(_), do: gettext("Проверьте данные операции.")
end
