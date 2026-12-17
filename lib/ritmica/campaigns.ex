defmodule Ritmica.Campaigns do
  @moduledoc "Frozen marketing audiences and recipient-level delivery progress."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, CRM, Customers, Notifications, Repo}
  alias Ritmica.Campaigns.{Campaign, Recipient}
  alias Ritmica.CRM.Segment
  alias Ritmica.Customers.Consent
  alias Ritmica.Notifications.Rule

  def list(actor, org) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      {:ok,
       Repo.all(from(c in Campaign, where: c.organization_id == ^org, order_by: [desc: c.id]))}
    end)
  end

  def page(actor, org, requested) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      query = from(c in Campaign, where: c.organization_id == ^org, order_by: [desc: c.id])
      {:ok, Ritmica.ListPage.read(query, requested)}
    end)
  end

  def summary(actor, org, id) when is_integer(id) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      with {:ok, campaign} <- Access.found(Repo.get_by(Campaign, organization_id: org, id: id)) do
        counts =
          Repo.all(
            from(r in Recipient,
              where: r.organization_id == ^org and r.campaign_id == ^id,
              group_by: r.status,
              select: {r.status, count(r.id)}
            )
          )

        {:ok, {campaign, Map.new(counts)}}
      end
    end)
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

  defp audience_preview(query, channel) do
    latest =
      from(c in Consent,
        where:
          c.organization_id == parent_as(:audience).organization_id and
            c.customer_id == parent_as(:audience).id and c.purpose == "marketing",
        order_by: [desc: c.id],
        limit: 1,
        select: %{granted: c.granted}
      )

    selected =
      from(c in query,
        join: root in Ritmica.Customers.Customer,
        on: root.id == c.person_id and root.organization_id == c.organization_id,
        left_lateral_join: consent in subquery(latest),
        on: true,
        limit: 1001,
        select: {c, root.account_id, consent.granted}
      )

    rows =
      for {local, account, granted} <- Repo.all(selected),
          customer = %{local | account_id: account},
          do: {customer.id, exclusion(customer, channel, granted == true)}

    %{
      rows: rows,
      counts: Enum.frequencies_by(rows, &elem(&1, 1)),
      fingerprint: :crypto.hash(:sha256, :erlang.term_to_binary(rows))
    }
  end

  defp exclusion(customer, channel, granted) do
    cond do
      !granted -> "consent"
      channel == :sms and is_nil(customer.phone) -> "destination"
      channel == :push and is_nil(customer.account_id) -> "destination"
      true -> nil
    end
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
                  else: if(!enabled?(org, channel), do: :channel_disabled)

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

  def results(actor, org, id, status, limit, after_id, direction)
      when direction in [:asc, :desc] and is_integer(id) and is_integer(limit) and limit in 1..100 and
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

  def results(_, _, _, _, _, _, _), do: {:error, :invalid_filters}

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

        enqueue(org, ids)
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
             {:ok, _} <- enqueue(org, for(row <- rows, row.status == :pending, do: row.id)),
             {:ok, _} <- Audit.record(actor, org, "campaign.started", campaign.id) do
          {:ok, campaign.id}
        end
    end
  end

  defp enqueue(org, ids) do
    Enum.reduce_while(ids, {:ok, 0}, fn id, {:ok, count} ->
      args = Ritmica.OrganizationJobs.args(org, :recipient_id, id)

      case args |> Ritmica.Campaigns.Worker.new() |> Oban.insert() do
        {:ok, _} -> {:cont, {:ok, count + 1}}
        error -> {:halt, error}
      end
    end)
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
    local = Customers.lock_contact(row.organization_id, row.customer_id)

    root =
      Repo.get_by!(Ritmica.Customers.Customer,
        organization_id: row.organization_id,
        id: local.person_id
      )

    customer = %{local | account_id: root.account_id}

    reason =
      if :crm in organization.enabled_blocks && enabled?(row.organization_id, campaign.channel),
        do:
          exclusion(customer, campaign.channel, Customers.consent_granted?(customer, "marketing")),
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
      !enabled?(org, channel) -> :channel_disabled
      !Notifications.campaign_channel_available?(org, channel) -> :provider_not_configured
      true -> nil
    end
  end

  defp enabled?(org, channel) do
    case Repo.one(
           from(r in Rule,
             where:
               r.organization_id == ^org and r.event == :campaign and
                 r.channel == ^channel,
             lock: "FOR SHARE"
           )
         ) do
      %Rule{enabled: true} -> true
      _ -> false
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
