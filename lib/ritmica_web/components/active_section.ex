defmodule RitmicaWeb.WorkplaceSidebar.ActiveSection do
  @moduledoc false

  def current_section(%{section: section}) when section in ["services", "categories"],
    do: section

  def current_section(%{section: "promotions"}), do: :branch_promotions
  def current_section(%{section: section}) when is_binary(section), do: :settings_index

  def current_section(%{section: key}) when key in [:network_analytics, :staff_analytics],
    do: :network_report

  def current_section(%{section: key})
      when key in [
             :network_branches,
             :network_settings,
             :connections,
             :network_profile,
             :network_team,
             :network_roles,
             :network_payments,
             :stores,
             :online_availability
           ],
      do: :settings_index

  def current_section(%{section: :audit}), do: :settings_index
  def current_section(%{section: :visit_exchange}), do: :journal
  def current_section(%{section: :groups, organization: %{role: :performer}}), do: :journal
  def current_section(%{section: section}), do: section

  def active?(links, section), do: Enum.any?(links, fn {key, _, _} -> key == section end)
end
