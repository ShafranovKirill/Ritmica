defmodule RitmicaWeb.CustomerReturn do
  @moduledoc false

  @crm_filters ~w(section branch name add members_page visit_state inactive_days branch_id category_id member_status lifecycle reason stage tag last_visit_from last_visit_until pass_status turnover_min turnover_max currency segment current after page sort campaign status)
  @crm_keys Enum.map(@crm_filters, &("crm_" <> &1))
  @return_keys ~w(standalone q cursor sort tab before entries_page via page_ref from_schedule network_return network_source customer_history_return) ++
                 @crm_keys
  @visit_keys Enum.map(@return_keys, &("client_" <> &1))

  def crm_keys, do: @crm_keys
  def visit_keys, do: @visit_keys

  def crm_filters, do: @crm_filters
  def return_keys, do: @return_keys
end
