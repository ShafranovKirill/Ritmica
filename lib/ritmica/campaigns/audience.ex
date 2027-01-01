defmodule Ritmica.Campaigns.Audience do
  @moduledoc false
  alias Ritmica.Customers

  def audience_preview(query, channel, context) do
    captured_at = DateTime.utc_now()

    {people, _} =
      Customers.marketing_contacts(query)
      |> Enum.map_reduce(MapSet.new(), fn {local, account, granted}, seen ->
        customer = %{local | account_id: account}
        destination = if channel == :sms, do: customer.phone, else: account
        keys = [{:person, customer.person_id}, {:destination, destination}]

        reason =
          exclusion(customer, channel, granted == true) ||
            if(Enum.any?(keys, &MapSet.member?(seen, &1)), do: "duplicate")

        seen = if reason, do: seen, else: Enum.reduce(keys, seen, &MapSet.put(&2, &1))

        {%{
           id: customer.id,
           name: customer.name,
           branch_id: customer.branch_id,
           category_id: customer.category_id,
           reason: reason,
           destination: destination
         }, seen}
      end)

    people =
      people
      |> Ritmica.Campaigns.Relations.rows(:live_audience, {:segment, elem(context, 0)}, :customer)

    rows = Enum.map(people, &{&1.id, &1.reason})

    %{
      captured_at: captured_at,
      rows: rows,
      people: Enum.map(people, &Map.delete(&1, :destination)),
      counts: Enum.frequencies_by(rows, &elem(&1, 1)),
      fingerprint: :crypto.hash(:sha256, :erlang.term_to_binary({context, channel, people}))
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
