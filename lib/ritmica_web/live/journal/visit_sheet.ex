defmodule RitmicaWeb.VisitSheet do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  import RitmicaWeb.JournalComponents, only: [local: 3, status_label: 1]
  import RitmicaWeb.JournalPaths, only: [journal_path: 3, visit_path: 3]

  defmodule Navigation do
    @enforce_keys [:params, :client_path, :return_to, :label, :external?]
    defstruct @enforce_keys
  end

  def navigation(params, org, branch, client_path, origins) do
    {url, label} =
      Enum.find(origins, {nil, gettext("Вернуться в расписание")}, fn {url, _} -> url end)

    %Navigation{
      params: params,
      client_path: client_path,
      return_to: url || journal_path(org, branch, params),
      external?: !is_nil(url),
      label: label
    }
  end

  def editable?(visit, org) do
    org.role in [:owner, :admin] && !visit.session_id && visit.status in [:booked, :confirmed]
  end

  attr(:visit, :map, required: true)
  attr(:organization, :map, required: true)
  attr(:branch_name, :string, required: true)
  attr(:context, :map, required: true)
  attr(:navigation, Navigation, required: true)
  attr(:history, :list, required: true)
  attr(:tab, :string, required: true)
  attr(:action, :string, default: nil)
  attr(:drawer?, :boolean, default: false)
  attr(:drawer_base, :string, default: nil)
  attr(:trigger, :string, default: nil)
  attr(:host_hook?, :boolean, default: false)
  attr(:session_edit_path, :string, default: nil)

  def visit_sheet(assigns), do: visit_sheet_markup(assigns)

  attr(:visit, :map, required: true)

  defp comment_save(assigns) do
    ~H"""
    <SaladUI.Button.button form={"visit-comment-#{@visit.id}"} class="work-button work-primary"
      type="submit" data-save-comment>
      <span class="work-save-label">{gettext("Сохранить комментарий")}</span>
      <span class="work-save-progress">{gettext("Сохранение…")}</span>
    </SaladUI.Button.button>
    """
  end

  defp panel_path(assigns, extra \\ %{}) do
    if assigns.drawer_base do
      RitmicaWeb.ScheduleDrawer.path(
        assigns.drawer_base,
        :visit,
        assigns.visit.id,
        Map.merge(assigns.navigation.params, extra)
      )
    else
      visit_path(
        assigns.organization.id,
        assigns.visit.id,
        Map.merge(assigns.navigation.params, extra)
      )
    end
  end

  embed_templates("visit_sheet.html", suffix: "_markup")

  defp event_label(:attendance_corrected), do: gettext("Результат посещения исправлен")
  defp event_label(:details_changed), do: gettext("Изменение записи")
  defp event_label(:comment_changed), do: gettext("Комментарий изменён")
  defp event_label(:comment_undone), do: gettext("Изменение комментария отменено")
  defp event_label(:attendance_changed), do: gettext("Отметка посещения изменена")
  defp event_label(:confirmed), do: gettext("Запись подтверждена")
  defp event_label(:completed), do: gettext("Визит завершён")
  defp event_label(:cancelled), do: gettext("Запись отменена")
  defp event_label(:no_show), do: gettext("Неявка")
  defp event_label(:rescheduled), do: gettext("Запись перенесена")
  defp event_label(:refund_started), do: gettext("Возврат начат")
  defp event_label(:refund_completed), do: gettext("Возврат выполнен")
end
