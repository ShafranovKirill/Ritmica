defmodule RitmicaWeb.OperationMessages do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  def message(:forbidden), do: gettext("Операция недоступна для вашей роли.")
  def message(:not_found), do: gettext("Объект недоступен.")
  def message(:branch_missing), do: gettext("Выберите доступную локацию.")
  def message(:offline), do: gettext("Не удалось загрузить данные. Повторите попытку.")

  def message(:invalid_selection), do: gettext("Проверьте выбранные значения и диапазон дат.")
  def message(:invalid_hours), do: gettext("Укажите целое число часов от 0 до 720.")
  def message(%Ecto.Changeset{}), do: gettext("Проверьте выделенные поля.")
  def message(_), do: gettext("Операцию не удалось выполнить. Повторите попытку.")
end
