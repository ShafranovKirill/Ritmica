defmodule RitmicaWeb.GrowthLive.CampaignRegistry do
  @moduledoc false

  import RitmicaWeb.AdminFields, only: [id: 1]
  alias Ritmica.{Campaigns, CRM, Notifications}

  def load(actor, org, params) do
    with {:ok, campaigns} <-
           if(params["campaign"],
             do: {:ok, nil},
             else: Campaigns.page(actor, org.id, params["page"])
           ),
         {:ok, rules} <- Campaigns.rules(actor, org.id),
         {:ok, settings} <- channels(actor, org),
         {:ok, segments} <- CRM.available_segments(actor, org.id),
         {:ok, categories} <- CRM.categories(actor, org.id),
         {:ok, result} <- campaign_result(actor, org.id, params) do
      {:ok,
       %{
         rules: rules,
         campaign_channels: settings.campaign_channels,
         categories: categories,
         campaigns: campaigns,
         segments: segments,
         result: result
       }}
    end
  end

  def channels(actor, org) do
    with {:ok, rules} <- Notifications.list_rules(actor, org.id),
         {:ok, latest} <- Campaigns.latest_by_channel(actor, org.id) do
      permissions =
        for rule <- rules, rule.event == :campaign, into: %{}, do: {rule.channel, rule.enabled}

      channels =
        for channel <- [:sms, :push], into: %{} do
          {channel,
           %{
             allowed?: Map.get(permissions, channel, false),
             ready?: Notifications.campaign_channel_available?(org.id, channel),
             latest: latest[channel]
           }}
        end

      {:ok, %{campaign_channels: channels}}
    end
  end

  defp campaign_result(_, _, params) when not is_map_key(params, "campaign"), do: {:ok, nil}

  defp campaign_result(actor, org, params) do
    with campaign_id when is_integer(campaign_id) <- id(params["campaign"]),
         {:ok, {campaign, counts}} <- Campaigns.summary(actor, org, campaign_id),
         {:ok, outcomes} <- Campaigns.outcomes(actor, org, campaign_id),
         {:ok, page} <-
           Campaigns.results(
             actor,
             org,
             campaign_id,
             state(params["status"]),
             Ritmica.ListPage.size(),
             id(params["after"]) || 0,
             if(params["sort"] == "newest", do: :desc, else: :asc),
             Enum.find(reasons(), &(&1 == params["reason"]))
           ) do
      {:ok, %{campaign: campaign, page: page, counts: counts, outcomes: outcomes}}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def reasons, do: ~w(consent destination channel provider duplicate criteria access paused)
  def states, do: [:pending, :sending, :accepted, :delivered, :failed, :skipped, :unknown]

  defp state(raw), do: Enum.find(states(), &(Atom.to_string(&1) == raw))
end
