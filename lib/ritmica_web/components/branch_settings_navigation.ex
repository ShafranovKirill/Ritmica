defmodule RitmicaWeb.BranchSettingsNavigation do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{OperationsLive, StudioLive}

  def links(org, branch_id) do
    general =
      if StudioLive.allowed_section?(org, :settings_index, :settings),
        do: [
          {:settings_index, gettext("Основные"),
           StudioLive.path(org.id, :settings_index, branch_id)}
        ],
        else: []

    service =
      for {:audit, _} <- OperationsLive.sections(org),
          do: {:audit, gettext("Служебное"), OperationsLive.path(org.id, :audit, branch_id)}

    general ++ service
  end

  attr(:org, :map, required: true)
  attr(:branch_id, :integer, default: nil)
  attr(:current, :atom, required: true)

  def tabs(assigns) do
    assigns = assign(assigns, :links, links(assigns.org, assigns.branch_id))

    ~H"""
    <nav :if={length(@links) > 1} id="branch-settings-tabs" class="admin-tabs" aria-label={gettext("Настройки")}>
      <.link :for={{key, label, path} <- @links} navigate={path} aria-current={if key == @current, do: "page"}>
        {label}
      </.link>
    </nav>
    """
  end
end
