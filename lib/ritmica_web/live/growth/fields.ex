defmodule RitmicaWeb.GrowthLive.Fields do
  @moduledoc false

  def label(options, value),
    do:
      Enum.find_value(options, "—", fn {name, key} ->
        if to_string(key) == to_string(value), do: name
      end)

  def status(nil), do: "Без отправки"
  def status(:pending), do: "В очереди"
  def status(:sending), do: "Отправляется"
  def status(:accepted), do: "Принято провайдером"
  def status(:delivered), do: "Доставлено"
  def status(:processed), do: "Учтено"
  def status(:complete), do: "Загружено"
  def status(:failed), do: "Ошибка"
  def status(:unknown), do: "Не подтверждено"
  def status(:skipped), do: "Пропущено"
  def status(:superseded), do: "Заменено"

  def message(:forbidden), do: "Раздел недоступен для вашей роли или выключен."
  def message(:not_found), do: "Запись недоступна."
  def message(:provider_not_configured), do: "Провайдер для этого канала не подключён."
  def message(:channel_disabled), do: "Канал кампаний отключён."

  def message(:audience_changed),
    do: "Аудитория изменилась. Проверьте её ещё раз перед запуском."

  def message(:audience_too_large),
    do: "В сегменте больше 1000 клиентов. Уточните условия отбора."

  def message(:import_period_too_long), do: "Выберите для импорта период до 31 дня."
  def message(:direct_not_connected), do: "Для импорта нужно активное подключение Директа."
  def message(:invalid_period), do: "Проверьте даты периода."

  def message(%Ecto.Changeset{} = changeset) do
    labels = %{
      counter_id: "ID счётчика",
      goals: "Цели",
      direct_login: "Логин Директа",
      secret_ref: "Имя переменной",
      time_zone: "Часовой пояс",
      currency: "Валюта",
      include_vat: "НДС"
    }

    fields =
      changeset.errors
      |> Keyword.keys()
      |> Enum.uniq()
      |> Enum.map_join(", ", &Map.get(labels, &1, "Параметры"))

    "Проверьте поля — " <> fields <> "."
  end

  def message(_), do: "Не удалось сохранить или загрузить данные. Проверьте введённые значения."
end
