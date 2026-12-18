defmodule RitmicaWeb.LoyaltyNavigation do
  @moduledoc false

  def available?(%{role: role, enabled_blocks: blocks}) do
    role in [:owner, :admin] and Enum.any?(blocks, &(&1 in [:crm, :passes_and_gift_cards]))
  end

  def path(org, nil), do: "/panel/companies/#{org}/loyalty"
  def path(org, branch), do: path(org, nil) <> "?branch=#{branch}"
end
