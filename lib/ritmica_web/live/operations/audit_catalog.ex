defmodule RitmicaWeb.OperationsLive.AuditCatalog do
  @moduledoc "Shared labels and applied-value formatting for operation history."
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.Values

  def author(%{initiator: "system"}), do: gettext("Система")
  def author(%{actor: name}) when is_binary(name), do: name
  def author(entry), do: initiator(entry.initiator)

  @operations ~w(insert update delete)
  def operations, do: @operations
  def action_label("insert"), do: gettext("Создал")
  def action_label("update"), do: gettext("Изменил")
  def action_label("delete"), do: gettext("Удалил")
  def action_label(_), do: "—"

  def object_label(%{action: action})
      when action in ~w(workplace.staff_login workplace.login identity.login identity.client_login),
      do: gettext("Вход в кабинет")

  def object_label(%{action: action})
      when action in ~w(xlsx.export_downloaded report.export_downloaded),
      do: gettext("Скачивание файла")

  def object_label(%{action: "xlsx.import_started"}), do: gettext("Импорт Excel")
  def object_label(%{action: "xlsx.export_prepared"}), do: gettext("Экспорт Excel")
  def object_label(entry), do: subject_label(entry.subject_type)

  def transitions(entry, data) do
    entry.changes
    |> Enum.flat_map(fn {field, change} ->
      label = field_label(field)

      cond do
        is_nil(label) ->
          []

        Map.has_key?(change, "after") ->
          before =
            if entry.operation == "update" && !is_nil(change["before"]),
              do: change_value(entry, field, change["before"], data)

          [{label, before, change_value(entry, field, change["after"], data)}]

        entry.operation == "update" ->
          [{label, nil, gettext("Изменено")}]

        true ->
          []
      end
    end)
    |> Enum.sort()
  end

  def applied(%{operation: "delete"}, _), do: []

  def applied(entry, data) do
    entry.changes
    |> Enum.flat_map(fn {field, change} ->
      label = field_label(field)

      cond do
        is_nil(label) ->
          []

        Map.has_key?(change, "after") ->
          [{label, change_value(entry, field, change["after"], data)}]

        entry.operation == "update" ->
          [{label, gettext("Изменено")}]

        true ->
          []
      end
    end)
    |> Enum.sort_by(fn {label, value} -> {value == gettext("Изменено"), label} end)
  end

  def initiator("guest"), do: gettext("Гость")
  def initiator("system"), do: gettext("Система")
  def initiator("customer"), do: gettext("Клиент")
  def initiator("staff"), do: gettext("Сотрудник")
  def initiator("operator"), do: gettext("Администратор платформы")
  def initiator("account"), do: gettext("Пользователь")
  def initiator(_), do: gettext("Не указан")

  defp audit_value(nil), do: gettext("Очищено")
  defp audit_value(true), do: gettext("Да")
  defp audit_value(false), do: gettext("Нет")
  defp audit_value([]), do: "—"
  defp audit_value(value) when is_list(value), do: Enum.map_join(value, ", ", &audit_value/1)
  defp audit_value(value) when is_map(value), do: gettext("Изменено")
  defp audit_value(value), do: to_string(value)

  defp change_value(entry, "space_id", value, _zone) do
    entry |> Map.get(:space_names, %{}) |> Map.get(value, value) |> audit_value()
  end

  defp change_value(_, field, value, _zone)
       when field in ["price_minor", "amount_minor", "available_minor"] and is_integer(value),
       do: RitmicaWeb.Values.decimal(value)

  defp change_value(_, "favorites", values, data) when is_list(values) do
    labels =
      RitmicaWeb.SidebarContent.branch_destinations(data.org, data.branch)
      |> Map.new(fn {key, label, _} -> {key, label} end)

    values |> Enum.map(&Map.get(labels, &1, gettext("Раздел"))) |> audit_value()
  end

  defp change_value(_, field, value, _)
       when field in ["status", "attendance"] and is_binary(value) do
    case value do
      "succeeded" -> gettext("Успешно")
      "review" -> gettext("На проверке")
      "pending" -> gettext("В ожидании")
      "confirmed" -> gettext("Подтверждено")
      "cancelled" -> gettext("Отменено")
      "completed" -> gettext("Завершено")
      "no_show" -> gettext("Неявка")
      "failed" -> gettext("Ошибка")
      "refunded" -> gettext("Возврат")
      "active" -> gettext("Активно")
      _ -> value
    end
  end

  defp change_value(_, "day", value, _) when is_binary(value),
    do: Values.date_label(value) || "—"

  defp change_value(_, field, value, data)
       when field in ["starts_at", "ends_at", "cancelled_at", "attendance_closed_at"] and
              is_binary(value) do
    Values.local_stamp(value, data.branch.time_zone)
  end

  defp change_value(_entry, _field, value, _zone), do: audit_value(value)

  defp field_label("cancelled_at"), do: gettext("Отмена занятия")
  defp field_label("attendance_closed_at"), do: gettext("Посещение закрыто")
  defp field_label("name"), do: gettext("Название")
  defp field_label("favorites"), do: gettext("Избранное")
  defp field_label("enabled"), do: gettext("Включено")
  defp field_label("space_id"), do: gettext("Пространство")
  defp field_label("capacity"), do: gettext("Вместимость")
  defp field_label("starts_at"), do: gettext("Начало")
  defp field_label("ends_at"), do: gettext("Окончание")
  defp field_label("duration_minutes"), do: gettext("Длительность, мин")
  defp field_label("amount_minor"), do: gettext("Сумма")
  defp field_label("available_minor"), do: gettext("Остаток")
  defp field_label("price_minor"), do: gettext("Цена")
  defp field_label("service_id"), do: gettext("Услуга")
  defp field_label("performer_id"), do: gettext("Исполнитель")
  defp field_label("customer_id"), do: gettext("Клиент")
  defp field_label("series_id"), do: gettext("Серия занятий")
  defp field_label("branch_id"), do: gettext("Локация")
  defp field_label("status"), do: gettext("Статус")
  defp field_label("attendance"), do: gettext("Посещение")
  defp field_label("seats"), do: gettext("Места")
  defp field_label("public_booking_mode"), do: gettext("Онлайн-запись")
  defp field_label("active"), do: gettext("Активность")
  defp field_label("visible"), do: gettext("Видимость")
  defp field_label("position"), do: gettext("Позиция")
  defp field_label("currency"), do: gettext("Валюта")
  defp field_label("public"), do: gettext("Публичный доступ")
  defp field_label("day"), do: gettext("Дата")
  defp field_label("weekday"), do: gettext("День недели")
  defp field_label("time_zone"), do: gettext("Часовой пояс")
  defp field_label("booking_step_minutes"), do: gettext("Шаг записи, мин")
  defp field_label("booking_horizon_days"), do: gettext("Горизонт записи, дней")
  defp field_label("booking_notice_minutes"), do: gettext("Срок до записи, мин")
  defp field_label("points"), do: gettext("Баллы")
  defp field_label("percent"), do: gettext("Процент")
  defp field_label("granted"), do: gettext("Доступ")
  defp field_label("priority"), do: gettext("Приоритет")
  defp field_label("role"), do: gettext("Роль")
  defp field_label("address"), do: gettext("Адрес")
  defp field_label("tags"), do: gettext("Метки")
  defp field_label("buffer_before_minutes"), do: gettext("Перерыв до, мин")
  defp field_label("buffer_after_minutes"), do: gettext("Перерыв после, мин")
  defp field_label("category_id"), do: gettext("Категория")
  defp field_label("widgets"), do: gettext("Виджеты")
  defp field_label("shortcuts"), do: gettext("Быстрые действия")
  defp field_label("compact_widgets"), do: gettext("Компактные виджеты")
  defp field_label("occupancy_id"), do: gettext("Занятость исполнителя")
  defp field_label("booking_id"), do: gettext("Визит")
  defp field_label("account_id"), do: gettext("Учётная запись")
  defp field_label(_), do: nil

  def subject_label("payment_store"), do: gettext("Реквизиты оплаты")
  def subject_label("counterparty"), do: gettext("Контрагент")
  def subject_label("payment_receipt"), do: gettext("Чек")
  def subject_label("role"), do: gettext("Роль")
  def subject_label("invitation"), do: gettext("Приглашение")
  def subject_label("account"), do: gettext("Учётная запись")
  def subject_label("benefit_type"), do: gettext("Тип продукта")
  def subject_label("branch"), do: gettext("Локация")
  def subject_label("branch_panel"), do: gettext("Быстрая панель")
  def subject_label("cash_entry"), do: gettext("Кассовая операция")
  def subject_label("category"), do: gettext("Категория")
  def subject_label("certificate"), do: gettext("Сертификат")
  def subject_label("certificate_entry"), do: gettext("Операция с сертификатом")
  def subject_label("class_series"), do: gettext("Серия занятий")
  def subject_label("class_session"), do: gettext("Занятие")
  def subject_label("customer"), do: gettext("Клиент")
  def subject_label("membership"), do: gettext("Сотрудник")
  def subject_label("membership_assignment"), do: gettext("Назначение сотрудника")
  def subject_label("offering"), do: gettext("Услуга исполнителя")
  def subject_label("organization"), do: gettext("Компания")
  def subject_label("organization_profile"), do: gettext("Профиль компании")
  def subject_label("owner_setup"), do: gettext("Настройка кабинета")
  def subject_label("pass"), do: gettext("Абонемент")
  def subject_label("pass_entry"), do: gettext("Операция с абонементом")
  def subject_label("payment_attempt"), do: gettext("Платёж")
  def subject_label("payment_share"), do: gettext("Часть платежа")
  def subject_label("performer"), do: gettext("Исполнитель")
  def subject_label("performer_assignment"), do: gettext("Назначение исполнителя")
  def subject_label("publication"), do: gettext("Форма записи")
  def subject_label("publication_version"), do: gettext("Версия формы")
  def subject_label("receipt"), do: gettext("Чек")
  def subject_label("schedule_rule"), do: gettext("Правило расписания")
  def subject_label("service"), do: gettext("Услуга")
  def subject_label("service_assignment"), do: gettext("Назначение услуги")
  def subject_label("site_address"), do: gettext("Адрес сайта")
  def subject_label("booking"), do: gettext("Запись")
  def subject_label("space"), do: gettext("Пространство")
  def subject_label("promotion"), do: gettext("Акция")
  def subject_label("note"), do: gettext("Заметка")
  def subject_label("dashboard_layout"), do: gettext("Сводка компании")
  def subject_label("branch_overview_layout"), do: gettext("Сводка локации")
  def subject_label("notification_rule"), do: gettext("Правило уведомлений")
  def subject_label("wait_entry"), do: gettext("Лист ожидания")
  def subject_label("wait_invitation"), do: gettext("Приглашение")
  def subject_label("calendar_link"), do: gettext("Ссылка на календарь")
  def subject_label("data_exchange_file"), do: gettext("Файл обмена")
  def subject_label("payroll_statement"), do: gettext("Расчётный лист")
  def subject_label("online_hours"), do: gettext("Часы записи")
  def subject_label("analytics_connection"), do: gettext("Подключение аналитики")
  def subject_label(nil), do: gettext("Без объекта")
  def subject_label(_), do: gettext("Другое")
end
