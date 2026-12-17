defmodule RitmicaWeb.OperationsLive.AuditRegistry do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  import RitmicaWeb.OperationsLive.RegistryFilters, only: [period: 1, time: 2]
  alias Ritmica.Audit
  alias RitmicaWeb.OperationsLive

  embed_templates("audit_registry.html")

  def load(actor, %{org: org, branches: branches}, params) do
    branch = id(params["filter_branch"])
    branch = if Enum.any?(branches, &(&1.id == branch)), do: branch

    filters =
      period(params)
      |> Map.merge(%{
        branch: branch,
        actor: id(params["actor"]),
        action: params["action"],
        subject_type: params["subject_type"],
        subject: id(params["subject"]),
        subject_key: if(id(params["subject"]), do: nil, else: params["subject"])
      })
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    with {:ok, page} <-
           Audit.overview(actor, org.id, filters, parse_audit_cursor(params["before"])),
         {:ok, detail} <- detail(actor, org.id, params["record"]) do
      {:ok, %{audit: page, audit_detail: detail}}
    end
  end

  defp detail(_, _, nil), do: {:ok, nil}

  defp detail(actor, org, raw) do
    case String.split(raw, ":", parts: 2) do
      [source, raw_id] when source in ["audit", "visit"] ->
        case id(raw_id) do
          nil -> {:ok, nil}
          id -> Audit.detail(actor, org, source, id)
        end

      _ ->
        {:ok, nil}
    end
  end

  defp path(org, branch, params), do: OperationsLive.path(org, :audit, branch, params)

  defp audit_cursor(row),
    do: "#{DateTime.to_unix(row.date, :microsecond)}:#{row.source}:#{row.id}"

  defp parse_audit_cursor(raw) when is_binary(raw) and byte_size(raw) <= 50 do
    with [time, source, number] when source in ["audit", "visit"] <- String.split(raw, ":"),
         {value, ""} <- Integer.parse(time),
         {:ok, date} <- DateTime.from_unix(value, :microsecond),
         event when is_integer(event) <- id(number) do
      {date, source, event}
    else
      _ -> nil
    end
  end

  defp parse_audit_cursor(_), do: nil

  defp author(%{actor: name}) when is_binary(name), do: name
  defp author(%{initiator: "guest"}), do: gettext("Гость")
  defp author(%{initiator: "system"}), do: gettext("Система")
  defp author(_), do: gettext("Автор не указан")

  defp operation("insert"), do: gettext("Создание")
  defp operation("update"), do: gettext("Изменение")
  defp operation("delete"), do: gettext("Удаление")
  defp operation(_), do: nil

  defp initiator("guest"), do: gettext("Гость")
  defp initiator("system"), do: gettext("Система")
  defp initiator("customer"), do: gettext("Клиент")
  defp initiator("staff"), do: gettext("Сотрудник")
  defp initiator("operator"), do: gettext("Оператор платформы")
  defp initiator("account"), do: gettext("Пользователь")
  defp initiator(_), do: gettext("Не указан")

  defp audit_value(nil), do: "—"
  defp audit_value(value) when is_list(value), do: Enum.join(value, ", ")
  defp audit_value(value), do: to_string(value)

  defp event_label(%{action: "category.saved", operation: "insert"}),
    do: gettext("Создана категория")

  defp event_label(%{action: "category.saved", operation: "update"}),
    do: gettext("Изменена категория")

  defp event_label(%{action: "visit.details_changed", changes: %{"space_id" => _}}),
    do: gettext("Изменено пространство визита")

  defp event_label(%{action: "class_session.changed", changes: %{"space_id" => _}}),
    do: gettext("Изменено пространство занятия")

  defp event_label(entry), do: audit_label(entry.action)

  defp change_value(entry, "space_id", value) do
    entry |> Map.get(:space_names, %{}) |> Map.get(value, value) |> audit_value()
  end

  defp change_value(_entry, _field, value), do: audit_value(value)

  defp field_label("name"), do: gettext("Название")
  defp field_label("favorites"), do: gettext("Избранное")
  defp field_label("enabled"), do: gettext("Включено")
  defp field_label("space_id"), do: gettext("Пространство")
  defp field_label(field), do: field

  defp audit_label("space.created"), do: gettext("Создано пространство")
  defp audit_label("space.updated"), do: gettext("Изменены настройки пространства")
  defp audit_label("space.archived"), do: gettext("Пространство в архиве")
  defp audit_label("space.restored"), do: gettext("Пространство восстановлено")
  defp audit_label("promotion.saved"), do: gettext("Сохранена акция")
  defp audit_label("promotion.shared"), do: gettext("Акция стала общей")
  defp audit_label("promotion.localized"), do: gettext("Акция оставлена в одном филиале")
  defp audit_label("promotion.enabled"), do: gettext("Акция включена в филиале")
  defp audit_label("promotion.disabled"), do: gettext("Акция отключена в филиале")
  defp audit_label("benefit_type.saved"), do: gettext("Сохранён тип продукта")
  defp audit_label("benefit_type.shared"), do: gettext("Тип продукта стал общим")
  defp audit_label("benefit_type.localized"), do: gettext("Тип продукта оставлен в одном филиале")
  defp audit_label("benefit_type.enabled"), do: gettext("Тип продукта включён в филиале")
  defp audit_label("benefit_type.disabled"), do: gettext("Тип продукта отключён в филиале")
  defp audit_label("category.saved"), do: gettext("Сохранена категория")
  defp audit_label("note.created"), do: gettext("Добавлена заметка")
  defp audit_label("branch_panel.updated"), do: gettext("Изменены настройки быстрой панели")
  defp audit_label("dashboard_layout.updated"), do: gettext("Изменена сводка организации")
  defp audit_label("branch_overview_layout.updated"), do: gettext("Изменена сводка филиала")
  defp audit_label("workplace.staff_login"), do: gettext("Вход в кабинет")
  defp audit_label("visit.confirmed"), do: gettext("Создан визит")
  defp audit_label("visit.comment_changed"), do: gettext("Изменён комментарий к визиту")
  defp audit_label("visit.attendance_changed"), do: gettext("Изменён статус посещения")
  defp audit_label("visit.attendance_corrected"), do: gettext("Исправлен итог посещения")
  defp audit_label("visit.rescheduled"), do: gettext("Визит перенесён")
  defp audit_label("visit.cancelled"), do: gettext("Визит отменён")
  defp audit_label("visit.completed"), do: gettext("Визит завершён")
  defp audit_label("visit.no_show"), do: gettext("Отмечена неявка")
  defp audit_label("xlsx.import_started"), do: gettext("Запущен импорт Excel")
  defp audit_label("xlsx.export_prepared"), do: gettext("Подготовлен экспорт Excel")
  defp audit_label("xlsx.export_downloaded"), do: gettext("Скачана выгрузка Excel")
  defp audit_label("customer.created"), do: gettext("Создан клиент")
  defp audit_label("customer.updated"), do: gettext("Изменена карточка клиента")
  defp audit_label("customer.consent_recorded"), do: gettext("Записано согласие клиента")
  defp audit_label("notification_rule.saved"), do: gettext("Сохранено правило уведомлений")
  defp audit_label("service.undo"), do: gettext("Отменено изменение услуги")
  defp audit_label("visit.comment_undo"), do: gettext("Отменено изменение комментария к визиту")
  defp audit_label("visit.comment_undone"), do: gettext("Отменено изменение комментария к визиту")
  defp audit_label("category.deleted"), do: gettext("Удалена категория")
  defp audit_label("category.undo"), do: gettext("Отменено изменение категории")

  defp audit_label(action) when action in ["branch.undo", "operator_branch.undo"],
    do: gettext("Отменено изменение филиала")

  defp audit_label("organization_name.undo"), do: gettext("Отменено переименование организации")
  defp audit_label(action), do: action
end
