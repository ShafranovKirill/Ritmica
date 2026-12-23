defmodule RitmicaWeb.WorkplaceSidebar.ActiveSection do
  @moduledoc false

  def current_section(%{section: section}) when section in ["services", "categories"],
    do: section

  def current_section(%{section: section, organization: org, branch: branch})
      when section in [:network_services, :network_service_categories] and not is_nil(org) and
             not is_nil(branch) do
    local = if section == :network_services, do: "services", else: "categories"

    if Ritmica.Permissions.available?(org, :edit_branch) &&
         List.keymember?(RitmicaWeb.ServiceNavigation.links(org, branch), local, 0),
       do: local,
       else: section
  end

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
             :team,
             :network_roles,
             :network_payments,
             :stores,
             :notification_rules,
             :campaign_channels,
             :pass_types,
             :certificate_types,
             :prepayment,
             :booking_settings,
             :online_availability
           ],
      do: :settings_index

  def current_section(%{section: :audit}), do: :settings_index
  def current_section(%{section: :visit_exchange}), do: :journal
  def current_section(%{section: :groups, organization: %{role: :performer}}), do: :journal
  def current_section(%{section: section}), do: section

  def active?(links, section), do: Enum.any?(links, fn {key, _, _} -> key == section end)
end
