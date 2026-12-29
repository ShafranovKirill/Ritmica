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
  attr(:history, :any, required: true)
  attr(:tab, :string, required: true)
  attr(:action, :string, default: nil)
  attr(:client_branch, :integer, default: nil)
  attr(:journal_base, :string, default: nil)
  attr(:panel_back, :any, default: nil)
  attr(:drawer_base, :string, default: nil)
  attr(:trigger, :string, default: nil)
  attr(:host_hook?, :boolean, default: false)
  attr(:session_edit_path, :string, default: nil)

  def visit_sheet(assigns) do
    nav = assigns.navigation

    client =
      if nav.client_path do
        trail =
          RitmicaWeb.EntityTrail.push(
            assigns.context.actor,
            assigns.organization.id,
            panel_path(assigns),
            nav.params
          )

        RitmicaWeb.EntityTrail.attach(nav.client_path, trail)
      end

    patch =
      if assigns.journal_base && nav.client_path do
        RitmicaWeb.JournalPanels.customer(assigns.journal_base, %{
          "client" => assigns.visit.customer.id,
          "client_branch" => assigns.client_branch
        })
      end

    assigns
    |> assign(:client_patch, patch)
    |> assign(:navigation, %{nav | client_path: client})
    |> visit_sheet_markup()
  end

  attr(:visit, :map, required: true)

  defp comment_save(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.button form={"visit-comment-#{@visit.id}"} variant="primary"
      type="submit" data-save-comment>
      <span class="work-save-label">{gettext("Сохранить комментарий")}</span>
      <span class="work-save-progress">{gettext("Сохранение…")}</span>
    </RitmicaWeb.WorkplaceControls.button>
    """
  end

  defp tabs(assigns) do
    tabs = [
      %{key: "details", title: gettext("Визит"), patch: panel_path(assigns)},
      %{key: "notes", title: gettext("Заметки"), patch: panel_path(assigns, %{"tab" => "notes"})},
      %{
        key: "history",
        title: gettext("История"),
        patch: panel_path(assigns, %{"tab" => "history"})
      }
    ]

    notes? = Ritmica.Permissions.available?(assigns.organization, :notes)

    assigns =
      assign(assigns, :visible_tabs, Enum.reject(tabs, &(&1.key == "notes" and not notes?)))

    ~H"""
    <RitmicaWeb.DetailPanel.tabs id="visit-sheet" class="work-visit-tabs"
      label={gettext("Карточка визита")} current={@tab} tab={@visible_tabs} />
    """
  end

  defp panel_path(assigns, extra \\ %{}) do
    if assigns.drawer_base do
      RitmicaWeb.DrawerPaths.path(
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
