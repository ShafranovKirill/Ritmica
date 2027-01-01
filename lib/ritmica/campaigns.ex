defmodule Ritmica.Campaigns do
  @moduledoc "Frozen marketing audiences and recipient-level delivery progress."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, CRM, Customers, Notifications, Repo}
  alias Ritmica.Campaigns.{Campaign, Recipient, Scenarios, Outcomes}
  alias Ritmica.CRM.Segment
  import Ritmica.Campaigns.Audience

  def list(actor, org) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      {:ok,
       Repo.all(
         from(c in Campaign,
           where: c.organization_id == ^org and (is_nil(c.scenario) or not is_nil(c.rule_id)),
           order_by: [desc: c.id]
         )
       )
       |> Ritmica.Campaigns.Relations.rows(:campaigns, {:company, org}, :campaign)}
    end)
  end

  def page(actor, org, requested) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      query =
        from(c in Campaign,
          where: c.organization_id == ^org and (is_nil(c.scenario) or not is_nil(c.rule_id)),
          order_by: [desc: c.id]
        )

      page = Ritmica.ListPage.read(query, requested)
      Ritmica.Campaigns.Relations.rows(page.rows, :campaigns, {:company, org}, :campaign)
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
                where:
                  c.organization_id == ^org and c.channel == ^channel and
                    (is_nil(c.scenario) or not is_nil(c.rule_id)),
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

  def preview(actor, org, segment_id, channel, body, scenario \\ nil)
      when channel in [:sms, :push] and is_integer(segment_id) do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with true <- CRM.valid_text?(body, 500),
           {:ok, segment, query} <- selection(member, segment_id, scenario) do
        audience =
          audience_preview(query, channel, {segment.id, segment.criteria, body, scenario})

        reason = channel_error(org, channel)

        {:ok,
         Map.merge(audience, %{
           people: CRM.Lifecycle.decorate(member, audience.people),
           criteria: segment.criteria,
           scenario: scenario,
           enabled: is_nil(reason),
           channel_error: reason
         })}
      else
        false -> {:error, :invalid_campaign}
        error -> error
      end
    end)
  end

  defp selection(member, id, scenario) do
    with {:ok, segment} <-
           Access.found(
             Repo.one(
               from(s in Segment,
                 where: s.organization_id == ^member.organization_id and s.id == ^id,
                 lock: "FOR SHARE"
               )
             )
           ),
         {:ok, query} <- CRM.audience(member, segment.criteria),
         {:ok, query} <- Scenarios.due(query, member, scenario, Scenarios.today()) do
      {:ok, segment, query}
    end
  end

  def rules(actor, org) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      {:ok,
       Repo.all(
         from(c in Campaign,
           where: c.organization_id == ^org and not is_nil(c.scenario) and is_nil(c.rule_id),
           order_by: [desc: c.id]
         )
       )
       |> Ritmica.Campaigns.Relations.rows(:campaign_rules, {:company, org}, :campaign)}
    end)
  end

  def save_rule(actor, org, key, segment_id, scenario, channel, body, fingerprint)
      when scenario in ~w(first return birthday expiry) and channel in [:sms, :push] and
             is_integer(segment_id) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :crm,
      fn member ->
        with true <- CRM.valid_text?(key, 100) and CRM.valid_text?(body, 500),
             {:ok, s, q} <- selection(member, segment_id, scenario),
             %{fingerprint: ^fingerprint} <-
               audience_preview(q, channel, {s.id, s.criteria, body, scenario}) do
          case Repo.get_by(Campaign, organization_id: org, request_key: key) do
            nil ->
              with {:ok, rule} <-
                     Repo.insert(%Campaign{
                       organization_id: org,
                       actor_id: actor,
                       segment_id: s.id,
                       request_key: key,
                       scenario: scenario,
                       channel: channel,
                       body: body,
                       criteria: s.criteria
                     }),
                   {:ok, _} <- Audit.record(actor, org, "campaign.configured", rule.id),
                   do: {:ok, rule.id}

            %{
              actor_id: ^actor,
              scenario: ^scenario,
              channel: ^channel,
              body: ^body,
              segment_id: ^segment_id,
              rule_id: nil
            } = rule ->
              {:ok, rule.id}

            _ ->
              {:error, :idempotency_conflict}
          end
        else
          false -> {:error, :invalid_campaign}
          %{fingerprint: _} -> {:error, :audience_changed}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def toggle(actor, org, id, active) when is_integer(id) and is_boolean(active) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :crm,
      fn member ->
        with {:ok, rule} <-
               Access.found(
                 Repo.one(
                   from(c in Campaign,
                     where:
                       c.organization_id == ^org and c.id == ^id and not is_nil(c.scenario) and
                         is_nil(c.rule_id),
                     lock: "FOR UPDATE"
                   )
                 )
               ),
             :ok <- if(active, do: ready(member, rule), else: :ok),
             {:ok, saved} <- Repo.update(change(rule, active: active)),
             {:ok, _} <-
               Audit.record(
                 actor,
                 org,
                 if(active, do: "campaign.enabled", else: "campaign.disabled"),
                 id
               ) do
          {:ok, saved}
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  defp ready(member, rule) do
    with true <- rule.actor_id == member.account_id,
         nil <- channel_error(member.organization_id, rule.channel),
         false <-
           Repo.exists?(
             from(c in Campaign,
               where:
                 c.organization_id == ^member.organization_id and c.active and
                   c.scenario == ^rule.scenario and c.id != ^rule.id
             )
           ),
         {:ok, s, _} <- selection(member, rule.segment_id, rule.scenario) do
      if s.enabled and s.criteria == rule.criteria, do: :ok, else: {:error, :segment_changed}
    else
      false -> {:error, :forbidden}
      true -> {:error, :scenario_active}
      reason when is_atom(reason) -> {:error, reason}
      error -> error
    end
  end

  def run_daily(actor, org) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :crm,
      fn member ->
        rules =
          Repo.all(
            from(c in Campaign,
              where: c.organization_id == ^org and c.actor_id == ^actor and c.active,
              order_by: c.id
            )
          )

        Enum.reduce_while(rules, {:ok, []}, fn rule, {:ok, ids} ->
          day = Scenarios.today()
          key = "daily-#{rule.scenario}-#{day}"

          with false <-
                 Repo.exists?(
                   from(c in Campaign, where: c.organization_id == ^org and c.request_key == ^key)
                 ),
               nil <- channel_error(org, rule.channel),
               {:ok, s, q} <- selection(member, rule.segment_id, rule.scenario),
               true <- s.enabled and s.criteria == rule.criteria,
               audience =
                 audience_preview(q, rule.channel, {s.id, s.criteria, rule.body, rule.scenario}),
               true <- length(audience.rows) in 1..1000,
               {:ok, id} <-
                 create(
                   actor,
                   org,
                   key,
                   s,
                   rule.channel,
                   rule.body,
                   audience,
                   audience.fingerprint,
                   rule,
                   day
                 ) do
            {:cont, {:ok, [id | ids]}}
          else
            {:error, reason} = error
            when reason not in [:forbidden, :not_found, :invalid_criteria] ->
              {:halt, error}

            _ ->
              {:cont, {:ok, ids}}
          end
        end)
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def outcomes(actor, org, id) do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with {:ok, _} <- Access.found(Repo.get_by(Campaign, organization_id: org, id: id)),
           do: {:ok, Outcomes.measure(member, id)}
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
             {:ok, segment, query} <- selection(member, segment_id, nil) do
          case Repo.get_by(Campaign, organization_id: org, request_key: key) do
            nil ->
              reason = channel_error(org, channel)

              if reason,
                do: {:error, reason},
                else:
                  create(
                    actor,
                    org,
                    key,
                    segment,
                    channel,
                    body,
                    audience_preview(query, channel, {segment.id, segment.criteria, body, nil}),
                    fingerprint,
                    nil,
                    nil
                  )

            %Campaign{
              scenario: nil,
              actor_id: ^actor,
              segment_id: ^segment_id,
              channel: ^channel,
              body: ^body
            } = campaign ->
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
      {:ok,
       Repo.all(from(r in query, select: %{customer_id: r.customer_id, status: r.status}))
       |> Ritmica.Campaigns.Relations.rows(
         :saved_audience,
         {:campaign, id},
         :customer,
         & &1.customer_id
       )}
    end)
  end

  def results(actor, org, id, status, limit, after_id, direction \\ :asc)

  def results(actor, org, id, status, limit, after_id, direction),
    do: results(actor, org, id, status, limit, after_id, direction, nil)

  def results(actor, org, id, status, limit, after_id, direction, reason)
      when reason in [
             nil,
             "consent",
             "destination",
             "channel",
             "provider",
             "duplicate",
             "criteria",
             "access",
             "paused"
           ] and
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

      entries =
        Enum.take(rows, limit)
        |> Ritmica.Campaigns.Relations.rows(:campaign_recipients, {:campaign, id}, :recipient)

      statuses = CRM.Lifecycle.lookup(member, Enum.map(entries, & &1.customer_id))
      entries = Enum.map(entries, &Map.put(&1, :lifecycle, statuses[&1.customer_id]))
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

        Ritmica.Campaigns.Relations.rows(
          ids,
          :campaign_recipients,
          {:campaign, id},
          :recipient,
          & &1
        )

        Ritmica.Campaigns.Worker.enqueue(org, ids)
      end
    end)
  end

  defp create(actor, org, key, segment, channel, body, audience, fingerprint, rule, day) do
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
                 rule_id: rule && rule.id,
                 scenario: rule && rule.scenario,
                 run_on: day,
                 criteria: segment.criteria,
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
                     status: if(reason, do: :skipped, else: :pending),
                     skip_reason: reason,
                     inserted_at: audience.captured_at,
                     updated_at: now
                   }
                 end),
                 returning: [:id, :status, :customer_id]
               ),
             :ok <-
               Ritmica.Campaigns.Relations.dispatch_customers(campaign.id, audience.rows, rows),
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
           case locked(org, id) do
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
        Ritmica.OrganizationJobs.transaction(org, fn -> deliver(locked(org, id)) end) |> unwrap()

      {:ok, :poll} ->
        Ritmica.OrganizationJobs.transaction(org, fn -> reconcile(locked(org, id)) end)
        |> unwrap()

      result ->
        unwrap(result)
    end
  end

  defp locked(org, id),
    do:
      Repo.one(
        from(r in Recipient,
          where: r.organization_id == ^org and r.id == ^id,
          lock: "FOR NO KEY UPDATE"
        )
      )
      |> tap(fn row ->
        Ritmica.Campaigns.Relations.rows(
          List.wrap(row),
          :locked_recipient,
          {:company, org},
          :recipient
        )
      end)

  defp deliver(%Recipient{status: :sending} = row) do
    campaign = Repo.get_by!(Campaign, organization_id: row.organization_id, id: row.campaign_id)
    organization = Ritmica.Blocks.lock_organization(row.organization_id, "FOR SHARE")
    customer = Customers.lock_marketing_contact(row.organization_id, row.customer_id)

    reason =
      cond do
        :crm not in organization.enabled_blocks or
            not Notifications.campaign_enabled?(row.organization_id, campaign.channel) ->
          "channel"

        not Notifications.campaign_channel_available?(row.organization_id, campaign.channel) ->
          "provider"

        true ->
          exclusion(customer, campaign.channel, Customers.consent_granted?(customer, "marketing")) ||
            changed_sms_card(campaign, row, customer) || recheck(campaign, row.customer_id)
      end

    if is_nil(reason) do
      message = %{
        key: "ritmica-campaign-#{row.organization_id}-#{row.id}",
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

  # Never redirect a queued SMS to a number edited after audience selection.
  # Use the card version instead of persisting an extra copy of the phone number.
  defp changed_sms_card(%{channel: :sms}, row, customer) do
    if DateTime.after?(customer.updated_at, row.inserted_at), do: "criteria"
  end

  defp changed_sms_card(_, _, _), do: nil

  defp recheck(campaign, id) do
    org = campaign.organization_id

    with {:ok, member} <- Access.authorize(campaign.actor_id, org, :manage),
         :ok <- running(campaign),
         {:ok, s, q} <- selection(member, campaign.segment_id, campaign.scenario),
         true <- is_nil(campaign.criteria) or campaign.criteria == s.criteria,
         true <- is_nil(campaign.rule_id) or s.enabled,
         true <- Repo.exists?(where(q, [c], c.id == ^id)) do
      nil
    else
      {:error, :forbidden} -> "access"
      :paused -> "paused"
      _ -> "criteria"
    end
  end

  defp running(%{rule_id: nil}), do: :ok

  defp running(c) do
    if c.run_on == Scenarios.today() and
         Repo.exists?(
           from(r in Campaign,
             where: r.organization_id == ^c.organization_id and r.id == ^c.rule_id and r.active
           )
         ), do: :ok, else: :paused
  end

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
