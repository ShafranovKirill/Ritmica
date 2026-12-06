defmodule RitmicaWeb.GrowthLive.CampaignRegistry do
  @moduledoc false

  import RitmicaWeb.AdminFields, only: [id: 1]
  alias Ritmica.{Campaigns, CRM, Notifications}

  def load(actor, org, params) do
    with {:ok, campaigns} <- Campaigns.list(actor, org.id),
         {:ok, segments} <- CRM.segments(actor, org.id),
         {:ok, result} <- campaign_result(actor, org.id, campaigns, params),
         {:ok, rules} <- Notifications.list_rules(actor, org.id) do
      channels =
        for rule <- rules, rule.event == :campaign, into: %{}, do: {rule.channel, rule.enabled}

      {:ok,
       %{campaigns: campaigns, segments: segments, result: result, campaign_channels: channels}}
    end
  end

  defp campaign_result(_, _, _, params) when not is_map_key(params, "campaign"), do: {:ok, nil}

  defp campaign_result(actor, org, campaigns, params) do
    with %{id: campaign_id} = campaign <- Enum.find(campaigns, &(&1.id == id(params["campaign"]))),
         {:ok, page} <-
           Campaigns.results(
             actor,
             org,
             campaign_id,
             state(params["status"]),
             100,
             id(params["after"]) || 0,
             if(params["sort"] == "newest", do: :desc, else: :asc)
           ),
         {:ok, results} <- Campaigns.results(actor, org, campaign_id) do
      {:ok, %{campaign: campaign, page: page, counts: Enum.frequencies_by(results, & &1.status)}}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def states, do: [:pending, :sending, :accepted, :delivered, :failed, :skipped, :unknown]

  defp state(raw), do: Enum.find(states(), &(Atom.to_string(&1) == raw))
end
