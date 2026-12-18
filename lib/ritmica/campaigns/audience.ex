defmodule Ritmica.Campaigns.Audience do
  @moduledoc false
  alias Ritmica.Customers

  def audience_preview(query, channel) do
    rows =
      for {local, account, granted} <- Customers.marketing_contacts(query),
          customer = %{local | account_id: account},
          do: {customer.id, exclusion(customer, channel, granted == true)}

    %{
      rows: rows,
      counts: Enum.frequencies_by(rows, &elem(&1, 1)),
      fingerprint: :crypto.hash(:sha256, :erlang.term_to_binary(rows))
    }
  end

  def exclusion(customer, channel, granted) do
    cond do
      !granted -> "consent"
      channel == :sms and is_nil(customer.phone) -> "destination"
      channel == :push and is_nil(customer.account_id) -> "destination"
      true -> nil
    end
  end
end
