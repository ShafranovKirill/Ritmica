defmodule Ritmica.Campaigns do
  @moduledoc "Frozen marketing audiences and recipient-level delivery progress."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, CRM, Customers, Notifications, Repo}
  alias Ritmica.Campaigns.{Campaign, Recipient}
  alias Ritmica.CRM.Segment
  import Ritmica.Campaigns.Audience

  def list(actor, org) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      {:ok,
       Repo.all(from(c in Campaign, where: c.organization_id == ^org, order_by: [desc: c.id]))}
    end)
  end

  def page(actor, org, requested) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      query = from(c in Campaign, where: c.organization_id == ^org, order_by: [desc: c.id])
      page = Ritmica.ListPage.read(query, requested)
      ids = Enum.map(page.rows, & &1.id)

      totals =
        Repo.all(
          from(r in Recipient,
            where: r.organization_id == ^org and r.campaign_id in ^ids,
            group_by: [r.campaign_id, r.status],
            select: {r.campaign_id, r.status, count(r.id)}
          )
        )
        |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})

      rows = Enum.map(page.rows, &Map.put(&1, :counts, Map.new(Map.get(totals, &1.id, []))))
      {:ok, %{page | rows: rows}}
    end)
  end

  def summary(actor, org, id) when is_integer(id) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      with {:ok, campaign} <- Access.found(Repo.get_by(Campaign, organization_id: org, id: id)) do
        {:ok, {campaign, status_counts(org, campaign.id)}}
      end
    end)
  end

  @doc "Current recipient statuses of the most recently created campaign on each supported channel."
  def latest_by_channel(actor, org) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      channels =
        for channel <- [:sms, :push], into: %{} do
          latest =
            Repo.one(
              from(c in Campaign,
                where: c.organization_id == ^org and c.channel == ^channel,
                order_by: [desc: c.id],
                limit: 1,
                select: %{id: c.id, started_at: c.inserted_at}
              )
            )

          {channel, if(latest, do: Map.put(latest, :counts, status_counts(org, latest.id)))}
        end

      {:ok, channels}
    end)
  end

  defp status_counts(org, id) do
    Repo.all(
      from(r in Recipient,
        where: r.organization_id == ^org and r.campaign_id == ^id,
        group_by: r.status,
        select: {r.status, count(r.id)}
      )
    )
    |> Map.new()
  end

  def preview(actor, org, segment_id, channel, body) when channel in [:sms, :push] do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with true <- CRM.valid_text?(body, 500),
           {:ok, segment} <-
             Access.found(Repo.get_by(Segment, organization_id: org, id: segment_id)),
           {:ok, query} <- CRM.audience(member, segment.criteria) do
        audience = audience_preview(query, channel)
        reason = channel_error(org, channel)
        {:ok, Map.merge(audience, %{enabled: is_nil(reason), channel_error: reason})}
      else
        false -> {:error, :invalid_campaign}
        error -> error
      end
    end)
  end

  def start(actor, org, key, segment_id, channel, body, fingerprint \\ nil)
      when channel in [:sms, :push] and is_integer(segment_id) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :crm,
      fn member ->
        with true <- CRM.valid_text?(key, 100) and CRM.valid_text?(body, 500),
             {:ok, segment} <-
               Access.found(Repo.get_by(Segment, organization_id: org, id: segment_id)),
             {:ok, query} <- CRM.audience(member, segment.criteria) do
          case Repo.get_by(Campaign, organization_id: org, request_key: key) do
            nil ->
              reason =
                if fingerprint,
                  do: channel_error(org, channel),
                  else: if(!Notifications.campaign_enabled?(org, channel), do: :channel_disabled)

              if reason,
                do: {:error, reason},
                else: create(actor, org, key, segment, channel, body, query, fingerprint)

            %Campaign{segment_id: ^segment_id, channel: ^channel, body: ^body} = campaign ->
              {:ok, campaign.id}

            _ ->
              {:error, :idempotency_conflict}
          end
        else
          false -> {:error, :invalid_campaign}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def results(actor, org, id) when is_integer(id) do
    with_recipients(actor, org, id, fn query, _member ->
      {:ok, Repo.all(from(r in query, select: %{customer_id: r.customer_id, status: r.status}))}
    end)
  end

  def results(actor, org, id, status, limit, after_id, direction \\ :asc)

  def results(actor, org, id, status, limit, after_id, direction),
    do: results(actor, org, id, status, limit, after_id, direction, nil)

  def results(actor, org, id, status, limit, after_id, direction, reason)
      when reason in [nil, "consent", "destination", "channel", "provider"] and
             direction in [:asc, :desc] and is_integer(id) and is_integer(limit) and
             limit in 1..100 and
             is_integer(after_id) and
             after_id in 0..9_223_372_036_854_775_807 and
             status in [
               nil,
               :pending,
               :sending,
               :accepted,
               :delivered,
               :failed,
               :skipped,
               :unknown
             ] do
    with_recipients(actor, org, id, fn query, member ->
      people = Customers.scoped_customers(member)
      query = if status, do: where(query, [r], r.status == ^status), else: query

      query = if reason, do: where(query, [r], r.skip_reason == ^reason), else: query
      query = exclude(query, :order_by)

      query =
        case {direction, after_id} do
          {_, 0} -> query
          {:asc, _} -> where(query, [r], r.id > ^after_id)
          {:desc, _} -> where(query, [r], r.id < ^after_id)
        end

      rows =
        Repo.all(
          from(r in query,
            left_join: c in subquery(people),
            on: c.id == r.customer_id,
            order_by: [{^direction, r.id}],
            limit: ^(limit + 1),
            select: %{
              id: r.id,
              customer_id: r.customer_id,
              status: r.status,
              updated_at: r.updated_at,
              skip_reason: r.skip_reason,
              customer_branch: c.branch_id,
              customer_name: c.name
            }
          )
        )

      entries = Enum.take(rows, limit)
      next = if length(rows) > limit, do: List.last(entries).id
      {:ok, %{rows: entries, next: next, order: :id, filters: %{status: status}}}
    end)
  end

  def results(_, _, _, _, _, _, _, _), do: {:error, :invalid_filters}

  defp with_recipients(actor, org, id, fun) do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with {:ok, _} <- Access.found(Repo.get_by(Campaign, organization_id: org, id: id)) do
        query =
          from(r in Recipient,
            where: r.organization_id == ^org and r.campaign_id == ^id,
            order_by: r.id
          )

        fun.(query, member)
      end
    end)
  end

  def resume(actor, org, id) when is_integer(id) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      with {:ok, _} <- Access.found(Repo.get_by(Campaign, organization_id: org, id: id)) do
        ids =
          Repo.all(
            from(r in Recipient,
              where:
                r.organization_id == ^org and r.campaign_id == ^id and
                  r.status in [:pending, :sending, :accepted],
              select: r.id
            )
          )

        Ritmica.Campaigns.Worker.enqueue(org, ids)
      end
    end)
  end

  defp create(actor, org, key, segment, channel, body, query, fingerprint) do
    audience = audience_preview(query, channel)

    cond do
      length(audience.rows) > 1000 ->
        {:error, :audience_too_large}

      fingerprint && fingerprint != audience.fingerprint ->
        {:error, :audience_changed}

      true ->
        with {:ok, campaign} <-
               Repo.insert(%Campaign{
                 organization_id: org,
                 actor_id: actor,
                 request_key: key,
                 segment_id: segment.id,
                 channel: channel,
                 body: body
               }),
             now = DateTime.utc_now(),
             {_, rows} <-
               Repo.insert_all(
                 Recipient,
                 Enum.map(audience.rows, fn {customer, reason} ->
                   %{
                     organization_id: org,
                     campaign_id: campaign.id,
                     customer_id: customer,
                     status: if(fingerprint && reason, do: :skipped, else: :pending),
                     skip_reason: if(fingerprint, do: reason),
                     inserted_at: now,
                     updated_at: now
                   }
                 end),
                 returning: [:id, :status]
               ),
             {:ok, _} <-
               Ritmica.Campaigns.Worker.enqueue(
                 org,
                 for(row <- rows, row.status == :pending, do: row.id)
               ),
             {:ok, _} <- Audit.record(actor, org, "campaign.started", campaign.id) do
          {:ok, campaign.id}
        end
    end
  end

  def process(org, id) do
    case Ritmica.OrganizationJobs.transaction(org, fn ->
           case locked(id) do
             %Recipient{status: :pending} = row ->
               save(row, :sending, nil, :send)

             %Recipient{status: :sending} = row ->
               if DateTime.diff(DateTime.utc_now(), row.updated_at) >= 30,
                 do: save(row, :unknown, nil, :ok),
                 else: {:ok, {:snooze, 30}}

             %Recipient{status: :accepted} ->
               {:ok, :poll}

             _ ->
               {:ok, :ok}
           end
         end) do
      {:ok, :send} ->
        Ritmica.OrganizationJobs.transaction(org, fn -> deliver(locked(id)) end) |> unwrap()

      {:ok, :poll} ->
        Ritmica.OrganizationJobs.transaction(org, fn -> reconcile(locked(id)) end) |> unwrap()

      result ->
        unwrap(result)
    end
  end

  defp locked(id),
    do: Repo.one(from(r in Recipient, where: r.id == ^id, lock: "FOR NO KEY UPDATE"))

  defp deliver(%Recipient{status: :sending} = row) do
    campaign = Repo.get_by!(Campaign, organization_id: row.organization_id, id: row.campaign_id)
    organization = Ritmica.Blocks.lock_organization(row.organization_id, "FOR SHARE")
    customer = Customers.lock_marketing_contact(row.organization_id, row.customer_id)

    reason =
      if :crm in organization.enabled_blocks &&
           Notifications.campaign_enabled?(row.organization_id, campaign.channel),
         do:
           exclusion(
             customer,
             campaign.channel,
             Customers.consent_granted?(customer, "marketing")
           ),
         else: "channel"

    if is_nil(reason) do
      message = %{
        key: "ritmica-campaign-#{row.id}",
        organization_id: row.organization_id,
        phone: customer.phone,
        account_id: customer.account_id,
        event: :campaign,
        body: campaign.body
      }

      case Notifications.dispatch(campaign.channel, message) do
        {:delivered, id} -> save(row, :delivered, id, :ok)
        {:accepted, id} -> save(row, :accepted, id, {:snooze, 60})
        {:unknown, id} -> save(row, :unknown, id, :ok)
        :unavailable -> skip(row, "provider")
        :failed -> save(row, :failed, nil, :ok)
      end
    else
      skip(row, reason)
    end
  end

  defp deliver(_), do: {:ok, :ok}

  defp reconcile(%Recipient{status: :accepted} = row) do
    campaign = Repo.get_by!(Campaign, organization_id: row.organization_id, id: row.campaign_id)

    case Notifications.delivery_status(campaign.channel, row.organization_id, row.provider_id) do
      :delivered ->
        save(row, :delivered, row.provider_id, :ok)

      :failed ->
        save(row, :failed, row.provider_id, :ok)

      :unknown ->
        if DateTime.diff(DateTime.utc_now(), row.updated_at, :hour) < 24,
          do: {:ok, {:snooze, 300}},
          else: save(row, :unknown, row.provider_id, :ok)
    end
  end

  defp reconcile(_), do: {:ok, :ok}

  defp channel_error(org, channel) do
    cond do
      !Notifications.campaign_enabled?(org, channel) -> :channel_disabled
      !Notifications.campaign_channel_available?(org, channel) -> :provider_not_configured
      true -> nil
    end
  end

  defp skip(recipient, reason) do
    with {:ok, _} <- Repo.update(change(recipient, status: :skipped, skip_reason: reason)),
         do: {:ok, :ok}
  end

  defp save(recipient, status, provider_id, result) do
    with {:ok, _} <- Repo.update(change(recipient, status: status, provider_id: provider_id)),
         do: {:ok, result}
  end

  defp unwrap({:ok, result}), do: result
  defp unwrap(error), do: error

  defmodule Worker do
    use Oban.Worker, queue: :notifications, unique: [period: :infinity, states: :incomplete]

    def enqueue(org, ids) do
      Enum.reduce_while(ids, {:ok, 0}, fn id, {:ok, count} ->
        args = Ritmica.OrganizationJobs.args(org, :recipient_id, id)

        case args |> new() |> Oban.insert() do
          {:ok, _} -> {:cont, {:ok, count + 1}}
          error -> {:halt, error}
        end
      end)
    end

    @impl Oban.Worker
    def timeout(_), do: :timer.seconds(15)

    @impl Oban.Worker
    def perform(%Oban.Job{
          args: %{"version" => 1, "organization_id" => org, "recipient_id" => id}
        }),
        do: Ritmica.Campaigns.process(org, id)

    def perform(_job), do: {:cancel, :unsupported_job}
  end
end
