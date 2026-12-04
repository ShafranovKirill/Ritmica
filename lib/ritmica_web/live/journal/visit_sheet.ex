defmodule RitmicaWeb.VisitSheet do
  @moduledoc false
  use Phoenix.Component

  import RitmicaWeb.JournalComponents, only: [local: 3, status_label: 1]
  import RitmicaWeb.JournalPaths, only: [journal_path: 3, visit_path: 3]

  attr(:visit, :map, required: true)
  attr(:organization, :map, required: true)
  attr(:branch_name, :string, required: true)
  attr(:context, :map, required: true)
  attr(:params, :map, required: true)
  attr(:actor, :integer, required: true)
  attr(:work_token, :string, required: true)
  attr(:client_path, :string, required: true)
  attr(:client_return, :string, required: true)
  attr(:group_return, :string, required: true)
  attr(:conversion_return, :string, required: true)
  attr(:history, :list, required: true)
  attr(:tab, :string, required: true)
  attr(:expected, :integer, required: true)
  attr(:key, :string, required: true)
  attr(:draft, :string, required: true)
  attr(:saved_comment, :string, required: true)
  attr(:field_error, :string, required: true)
  attr(:visit_notice, :string, required: true)

  def visit_sheet(assigns), do: visit_sheet_markup(assigns)

  embed_templates("visit_sheet.html", suffix: "_markup")

  defp event_label(:attendance_corrected), do: "Результат посещения исправлен"
  defp event_label(:comment_changed), do: "Комментарий изменён"
  defp event_label(:attendance_changed), do: "Отметка посещения изменена"
  defp event_label(:confirmed), do: "Запись подтверждена"
  defp event_label(:completed), do: "Визит завершён"
  defp event_label(:cancelled), do: "Запись отменена"
  defp event_label(:no_show), do: "Неявка"
  defp event_label(:rescheduled), do: "Запись перенесена"
  defp event_label(:refund_started), do: "Возврат начат"
  defp event_label(:refund_completed), do: "Возврат выполнен"
end
