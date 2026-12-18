defmodule Ritmica.BlockKeys do
  @moduledoc false
  @block_keys [
    :online_booking,
    :group_classes,
    :payments,
    :passes_and_gift_cards,
    :crm,
    :advertising,
    :reports_and_payroll
  ]

  def block_keys, do: @block_keys
end
