defmodule RitmicaWeb.StoreNavigation do
  @moduledoc false
  def path(org), do: "/panel/companies/#{org}/network/settings/payments"

  def path(org, nil), do: path(org)
  def path(org, bid), do: path(org) <> "?branch=#{bid}"

  def available?(org),
    do: :payments in org.enabled_blocks && Ritmica.Permissions.available?(org, :payment_stores)
end
