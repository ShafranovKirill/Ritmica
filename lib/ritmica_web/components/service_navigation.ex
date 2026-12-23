defmodule RitmicaWeb.ServiceNavigation do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{GroupNavigation, StudioNavigation}

  def links(_, nil), do: []

  def links(org, branch) do
    catalog =
      for {section, label} <- StudioNavigation.sections(org),
          section in ["services", "categories"] do
        {section, label, StudioNavigation.path(org.id, section, branch.id)}
      end

    if GroupNavigation.enabled?(org) && GroupNavigation.manager?(org) &&
         !GroupNavigation.pro_schedule?(org) do
      catalog ++
        [{:groups, gettext("Групповые занятия"), GroupNavigation.path(org.id, branch.id)}]
    else
      catalog
    end
  end

  attr(:org, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:current, :any, required: true)

  def tabs(assigns) do
    ~H"""
    <RitmicaWeb.AdminFields.header_tabs id="branch-service-tabs" label={gettext("Услуги")}>
      <.link :for={{key, label, target} <- links(@org, @branch)} navigate={target}
        aria-current={if key == @current, do: "page"}>{label}</.link>
    </RitmicaWeb.AdminFields.header_tabs>
    """
  end
end
