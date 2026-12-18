defmodule RitmicaWeb.FinanceNavigation do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  def manager?(org), do: org.role in [:owner, :admin]

  defp localized_finance(),
    do: [
      payments: gettext("Финансовые операции"),
      cash: gettext("Счета и кассы"),
      receipts: gettext("Чеки"),
      checkout: gettext("Приём оплаты")
    ]

  defp localized_benefits(),
    do: [
      types: gettext("Виды"),
      passes: gettext("Выданные абонементы"),
      certificates: gettext("Выданные сертификаты")
    ]

  def read_finance_sections(org) do
    if manager?(org) and Ritmica.Permissions.available?(org, :finance) and
         :payments in org.enabled_blocks do
      Enum.reject(localized_finance(), fn {key, _} -> key == :checkout and org.role != :owner end)
    else
      []
    end
  end

  def read_benefit_sections(org) do
    if manager?(org) and Ritmica.Permissions.available?(org, :finance) and
         :passes_and_gift_cards in org.enabled_blocks,
       do: localized_benefits(),
       else: []
  end

  def finance_sections(org), do: read_finance_sections(org)
  def benefit_sections(org), do: read_benefit_sections(org)

  def path(org, section, branch, params \\ %{}) do
    finance_path(org, section, branch, params)
  end

  def catalog_path(org, kind, branch, params \\ %{}) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    "/panel/companies/#{org}/network/loyalty/#{kind}" <>
      if(map_size(query) == 0, do: "", else: "?" <> URI.encode_query(query))
  end

  defp finance_path(org, section, branch, params) do
    query = if branch, do: Map.put(params, "branch", branch), else: params

    "/panel/companies/#{org}/finance/#{section}" <>
      if(map_size(query) == 0, do: "", else: "?" <> URI.encode_query(query))
  end
end
