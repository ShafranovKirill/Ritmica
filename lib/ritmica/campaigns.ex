defmodule Ritmica.Campaigns do
  @moduledoc "Frozen marketing audiences and recipient-level delivery progress."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, CRM, Customers, Notifications, Repo}
  alias Ritmica.Campaigns.{Campaign, Recipient}
  alias Ritmica.CRM.Segment
  alias Ritmica.Notifications.Rule

  def start(actor, org, key, segment_id, channel, body)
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
              if enabled?(org, channel) do
                create(actor, org, key, segment, channel, body, query)
              else
                {:error, :channel_disabled}
              end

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
    with_recipients(actor, org, id, fn query ->
      {:ok, Repo.all(from(r in query, select: %{customer_id: r.customer_id, status: r.status}))}
    end)
  end

  def results(actor, org, id, status, limit, after_id)
      when is_integer(id) and is_integer(limit) and limit in 1..100 and is_integer(after_id) and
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
    with_recipients(actor, org, id, fn query ->
      query = if status, do: where(query, [r], r.status == ^status), else: query

      rows =
        Repo.all(
          from(r in query,
            where: r.id > ^after_id,
            limit: ^(limit + 1),
            select: map(r, [:id, :customer_id, :status, :updated_at])
          )
        )

      entries = Enum.take(rows, limit)
      next = if length(rows) > limit, do: List.last(entries).id
      {:ok, %{rows: entries, next: next, order: :id, filters: %{status: status}}}
    end)
  end

  def results(_, _, _, _, _, _), do: {:error, :invalid_filters}

  defp with_recipients(actor, org, id, fun) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      with {:ok, _} <- Access.found(Repo.get_by(Campaign, organization_id: org, id: id)) do
        query =
          from(r in Recipient,
            where: r.organization_id == ^org and r.campaign_id == ^id,
            order_by: r.id
          )

        fun.(query)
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

        enqueue(ids)
      end
    end)
  end

  defp create(actor, org, key, segment, channel, body, query) do
    customers = Repo.all(from(c in query, select: c.id, limit: 1001))

    if length(customers) > 1000 do
      {:error, :audience_too_large}
    else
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
               Enum.map(customers, fn customer ->
                 %{
                   organization_id: org,
                   campaign_id: campaign.id,
                   customer_id: customer,
                   status: :pending,
                   inserted_at: now,
                   updated_at: now
                 }
               end),
               returning: [:id]
             ),
           {:ok, _} <- enqueue(Enum.map(rows, & &1.id)),
           {:ok, _} <- Audit.record(actor, org, "campaign.started", campaign.id) do
        {:ok, campaign.id}
      end
    end
  end

  defp enqueue(ids) do
    Enum.reduce_while(ids, {:ok, 0}, fn id, {:ok, count} ->
      case %{recipient_id: id} |> Ritmica.Campaigns.Worker.new() |> Oban.insert() do
        {:ok, _} -> {:cont, {:ok, count + 1}}
        error -> {:halt, error}
      end
    end)
  end

  @doc false
  def process(id) do
    case Repo.transact(fn ->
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
      {:ok, :send} -> Repo.transact(fn -> deliver(locked(id)) end) |> unwrap()
      {:ok, :poll} -> Repo.transact(fn -> reconcile(locked(id)) end) |> unwrap()
      result -> unwrap(result)
    end
  end

  defp locked(id),
    do: Repo.one(from(r in Recipient, where: r.id == ^id, lock: "FOR NO KEY UPDATE"))

  defp deliver(%Recipient{status: :sending} = row) do
    campaign = Repo.get_by!(Campaign, organization_id: row.organization_id, id: row.campaign_id)
    organization = Ritmica.Blocks.lock_organization(row.organization_id, "FOR SHARE")
    customer = Customers.lock_contact(row.organization_id, row.customer_id)

    if :crm in organization.enabled_blocks && enabled?(row.organization_id, campaign.channel) &&
         Customers.consent_granted?(customer, "marketing") do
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
        :unavailable -> save(row, :skipped, nil, :ok)
        :failed -> save(row, :failed, nil, :ok)
      end
    else
      save(row, :skipped, nil, :ok)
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
    def perform(%Oban.Job{args: %{"recipient_id" => id}}), do: Ritmica.Campaigns.process(id)
  end
end
