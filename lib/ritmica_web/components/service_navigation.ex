defmodule RitmicaWeb.ServiceNavigation do
  alias RitmicaWeb.{GroupNavigation, NavigationItems, StudioNavigation}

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
        [{:groups, NavigationItems.label(:groups), GroupNavigation.path(org.id, branch.id)}]
    else
      catalog
    end
  end
end
