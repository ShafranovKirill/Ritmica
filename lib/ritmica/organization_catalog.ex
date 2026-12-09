defmodule Ritmica.OrganizationCatalog do
  @moduledoc "Checks the PostgreSQL 17 legacy catalog and ownership map before copying data."

  @directory Path.expand("../../priv/organization_storage", __DIR__)

  for file <- ["catalog.sql", "catalog.tsv", "catalog-restored-variants.tsv", "tables.tsv"] do
    @external_resource Path.join(@directory, file)
  end

  @catalog_query File.read!(Path.join(@directory, "catalog.sql"))
  @catalog File.read!(Path.join(@directory, "catalog.tsv"))
           |> String.split("\n", trim: true)
           |> Enum.map(&String.split(&1, "\t"))
           |> MapSet.new()

  @restored_variants File.read!(Path.join(@directory, "catalog-restored-variants.tsv"))
                     |> String.split("\n", trim: true)
                     |> Enum.map(&String.split(&1, "\t"))
                     |> MapSet.new()

  @rules File.read!(Path.join(@directory, "tables.tsv"))
         |> String.split("\n", trim: true)
         |> Map.new(fn line ->
           [table, _location, rule] = String.split(line, "\t")
           {table, rule}
         end)

  alias Ritmica.Repo

  @doc "Use a read-only snapshot of the database to be rehearsed."
  def verify do
    Repo.transact(fn ->
      with :ok <- verify_objects() do
        case verify_owners() do
          [] -> {:ok, :verified}
          issues -> {:error, {:unassigned_rows, issues}}
        end
      end
    end)
  end

  defp verify_objects do
    actual = Repo.query!(@catalog_query).rows |> MapSet.new()
    accepted = MapSet.union(@catalog, @restored_variants)

    keys =
      for [kind, name, relation, _] <- MapSet.intersection(actual, accepted),
          into: MapSet.new(),
          do: {kind, name, relation}

    missing =
      Enum.reject(@catalog, fn [kind, name, relation, _] ->
        MapSet.member?(keys, {kind, name, relation})
      end)
      |> Enum.sort()

    unknown = MapSet.difference(actual, accepted) |> Enum.sort()

    case {missing, unknown} do
      {[], []} -> :ok
      _ -> {:error, {:catalog_mismatch, %{missing: missing, unknown: unknown}}}
    end
  end

  defp verify_owners do
    for {table, rule} <- Enum.sort(@rules),
        rule != "global",
        condition = invalid_owner(table, rule),
        %{rows: [[count]]} =
          Repo.query!(
            "SELECT count(*) FROM public.#{table} r WHERE (#{condition}) IS DISTINCT FROM false"
          ),
        count > 0,
        do: {table, count}
  end

  defp invalid_owner(_, "direct"), do: unknown_org("r.organization_id")

  defp invalid_owner("audit_events", "optional:organization_id") do
    """
    CASE WHEN r.organization_id IS NOT NULL THEN #{unknown_org("r.organization_id")}
    ELSE NOT (r.branch_id IS NULL AND (r.action IN ('identity.login', 'workplace.login',
          'workplace.address_provisioned') OR r.action LIKE 'integration.%'
          OR (r.capture_transaction IS NOT NULL AND r.subject_type IN
            ('account', 'workplace_credential', 'client_email_credential', 'onboarding_draft')
            AND r.operation IN ('insert', 'update', 'delete')
            AND r.action = r.subject_type || CASE r.operation
              WHEN 'insert' THEN '.created' WHEN 'update' THEN '.updated' ELSE '.deleted' END)
          )) END
    """
  end

  defp invalid_owner("email_audit_events", "optional:organization_id") do
    unknown_org("r.organization_id")
  end

  defp invalid_owner("email_delivery_transitions", "through:notification_deliveries:delivery_id") do
    """
    NOT EXISTS (SELECT FROM public.notification_deliveries d WHERE d.id = r.delivery_id)
    """
  end

  defp invalid_owner(_, "through:" <> path) do
    [parent, key] = String.split(path, ":")

    """
    NOT EXISTS (SELECT FROM public.#{parent} p
      JOIN public.organizations o ON o.id = p.organization_id WHERE p.id = r.#{key})
    """
  end

  defp invalid_owner("notification_deliveries", "delivery") do
    """
    NOT CASE r.system_purpose
      WHEN 'workplace_login' THEN true
      WHEN 'challenge' THEN EXISTS (
        SELECT FROM public.email_challenges c WHERE c.id::text = r.system_key
      )
      WHEN 'workplace_invite' THEN EXISTS (
        SELECT FROM public.invitations i WHERE i.id::text = r.system_key
      )
      WHEN 'staff_invitation' THEN EXISTS (
        SELECT FROM public.invitations i WHERE i.id::text = r.system_key
      )
      WHEN 'email_changed' THEN (
        SELECT count(DISTINCT a.organization_id) = 1 AND bool_and(a.organization_id IS NOT NULL)
        FROM public.email_audit_events a
        WHERE a.purpose = 'email_change' AND a.outcome = 'completed'
          AND r.system_key IN (a.operation_id::text || ':old', a.operation_id::text || ':new')
      )
      ELSE r.system_purpose IS NULL AND EXISTS (
        SELECT FROM public.notification_rules n JOIN public.booking_events e
          ON n.organization_id = e.organization_id
        WHERE n.id = r.rule_id AND e.id = r.event_id
      )
    END
    """
  end

  defp unknown_org(expression) do
    "NOT EXISTS (SELECT FROM public.organizations o WHERE o.id = #{expression})"
  end
end
