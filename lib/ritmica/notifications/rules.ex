defmodule Ritmica.Notifications.Rules do
  @moduledoc false
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Repo}
  alias Ritmica.Identity.Membership
  alias Ritmica.Notifications.Rule
  import Ritmica.Notifications.Policy, only: [manage: 3, manage: 4]

  @events [
    :campaign,
    :confirmed,
    :reminder,
    :repeat_visit,
    :rescheduled,
    :cancelled,
    :refund_started,
    :refund_completed
  ]
  @channels [:push, :sms, :email]

  def delegate(actor, org, admin, enabled) when is_integer(admin) and is_boolean(enabled) do
    Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn _ ->
      with {:ok, membership} <-
             Access.found(
               Repo.one(
                 from(m in Membership,
                   where:
                     m.organization_id == ^org and m.account_id == ^admin and
                       m.role == :admin and is_nil(m.revoked_at)
                 )
               )
             ),
           {:ok, membership} <- Repo.update(change(membership, manage_notifications: enabled)),
           {:ok, _} <-
             Audit.record(actor, org, "notification_rules.permission_changed", membership.id) do
        {:ok, membership}
      end
    end)
  end

  def configure(actor, org, event, channel, enabled, lead_minutes \\ 1440)
      when event in @events and channel in @channels and is_boolean(enabled) and
             is_integer(lead_minutes) and lead_minutes in 0..43_200 do
    if channel == :email and event == :campaign do
      {:error, :invalid_channel}
    else
      configure_rule(actor, org, event, channel, enabled, lead_minutes)
    end
  end

  def configure_channels(actor, org, event, attrs, lead)
      when event in @events and event != :campaign and is_integer(lead) and lead in 0..43_200 do
    manage(
      actor,
      org,
      fn ->
        Enum.reduce_while(@channels, {:ok, :saved}, fn channel, acc ->
          enabled = Map.get(attrs, Atom.to_string(channel)) == "on"

          case configure(actor, org, event, channel, enabled, lead) do
            {:ok, _} -> {:cont, acc}
            error -> {:halt, error}
          end
        end)
      end,
      event
    )
  end

  defp configure_rule(actor, org, event, channel, enabled, lead_minutes) do
    manage(
      actor,
      org,
      fn ->
        changes = [enabled: enabled, lead_minutes: lead_minutes]

        with {:ok, rule} <-
               Repo.insert(
                 struct!(Rule, [organization_id: org, event: event, channel: channel] ++ changes),
                 on_conflict: [set: changes],
                 conflict_target: [:organization_id, :event, :channel],
                 returning: true
               ),
             {:ok, _} <- Audit.record(actor, org, "notification_rule.saved", rule.id) do
          {:ok, rule}
        end
      end,
      event
    )
  end

  def transport_status(actor, org) do
    manage(actor, org, fn ->
      {:ok,
       %{
         email: Ritmica.Mail.Postbox.configuration(),
         sms?: Ritmica.Channels.SMSAero.configured?(org)
       }}
    end)
  end

  def list_rules(actor, org) do
    manage(actor, org, fn ->
      {:ok,
       Repo.all(from(r in Rule, where: r.organization_id == ^org, order_by: [r.event, r.channel]))}
    end)
  end
end
