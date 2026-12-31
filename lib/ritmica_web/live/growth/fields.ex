defmodule RitmicaWeb.GrowthLive.Fields do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  def label(options, value),
    do:
      Enum.find_value(options, "—", fn {name, key} ->
        if to_string(key) == to_string(value), do: name
      end)

  def status(nil), do: gettext("Без отправки")
  def status(:pending), do: gettext("В очереди")
  def status(:sending), do: gettext("Отправляется")
  def status(:accepted), do: gettext("Принято провайдером")
  def status(:delivered), do: gettext("Доставлено")
  def status(:processed), do: gettext("Учтено")
  def status(:complete), do: gettext("Загружено")
  def status(:failed), do: gettext("Ошибка")
  def status(:unknown), do: gettext("Не подтверждено")
  def status(:skipped), do: gettext("Пропущено")
  def status(:superseded), do: gettext("Заменено")

  def skip_reason("duplicate"), do: gettext("Повторный адресат")
  def skip_reason("criteria"), do: gettext("Условия изменились")
  def skip_reason("access"), do: gettext("Нет прав на отправку")
  def skip_reason("paused"), do: gettext("Сценарий выключен или день прошёл")
  def skip_reason("consent"), do: gettext("Нет согласия на маркетинг")
  def skip_reason("destination"), do: gettext("Нет доступного адресата")
  def skip_reason("provider"), do: gettext("Провайдер канала недоступен")
  def skip_reason("channel"), do: gettext("Канал отключён")
  def skip_reason(_), do: "—"

  def message(:scenario_active), do: gettext("Сначала выключите другой сценарий этого типа.")

  def message(:segment_changed),
    do: gettext("Сегмент выключен или изменился. Включите его или создайте сценарий заново.")

  def message(:invalid_campaign),
    do: gettext("Выберите сценарий и введите сообщение до 500 символов.")

  def message(:forbidden), do: gettext("Раздел недоступен для вашей роли или выключен.")
  def message(:not_found), do: gettext("Запись недоступна.")
  def message(:provider_not_configured), do: gettext("Провайдер для этого канала не подключён.")
  def message(:channel_disabled), do: gettext("Канал кампаний отключён.")

  def message(:audience_changed),
    do: gettext("Аудитория изменилась. Проверьте её ещё раз перед запуском.")

  def message(:audience_too_large),
    do: gettext("В сегменте больше 1000 клиентов. Уточните условия отбора.")

  def message(:import_period_too_long), do: gettext("Выберите для импорта период до 31 дня.")

  def message(:direct_not_connected),
    do: gettext("Для импорта нужно активное подключение Директа.")

  def message(:invalid_turnover),
    do:
      gettext(
        "В фильтре «Оборот клиента» укажите обе суммы. Сумма «До» должна быть не меньше суммы «От»."
      )

  def message(:invalid_period), do: gettext("Проверьте даты периода.")

  def message(%Ecto.Changeset{} = changeset) do
    labels = %{
      counter_id: gettext("ID счётчика"),
      goals: gettext("Цели"),
      direct_login: gettext("Логин Директа"),
      secret_ref: gettext("Имя переменной"),
      time_zone: gettext("Часовой пояс"),
      currency: gettext("Валюта"),
      include_vat: gettext("НДС")
    }

    fields =
      changeset.errors
      |> Keyword.keys()
      |> Enum.uniq()
      |> Enum.map_join(", ", &Map.get(labels, &1, gettext("Параметры")))

    gettext("Проверьте поля — ") <> fields <> "."
  end

  def message(_),
    do: gettext("Не удалось сохранить или загрузить данные. Проверьте введённые значения.")
end
