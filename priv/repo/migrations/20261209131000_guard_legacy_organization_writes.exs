defmodule Ritmica.Repo.Migrations.GuardLegacyOrganizationWrites do
  use Ecto.Migration

  @directory Path.expand("../../../priv/organization_storage", __DIR__)

  for file <- ["tables.tsv", "legacy_delivery_owner.sql"] do
    @external_resource Path.join(@directory, file)
  end

  @rules @directory
         |> Path.join("tables.tsv")
         |> File.read!()
         |> String.split("\n", trim: true)
         |> Enum.flat_map(fn line ->
           case String.split(line, "\t") do
             [table, location, rule] when location in ["studio", "split"] -> [{table, rule}]
             _ -> []
           end
         end)
  @delivery_owner File.read!(Path.join(@directory, "legacy_delivery_owner.sql"))

  def up do
    execute("SET LOCAL lock_timeout = '2s'")

    execute("""
    CREATE FUNCTION platform.assert_legacy_route(org_id bigint) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    DECLARE
      route platform.organization_routes;
    BEGIN
      IF org_id IS NULL THEN
        RETURN;
      END IF;

      SELECT * INTO route FROM platform.organization_routes
        WHERE organization_id = org_id FOR SHARE;

      IF route.state = 'paused' OR (route.source = 'studio' AND EXISTS (
        SELECT FROM platform.organization_transfers
        WHERE organization_id = org_id AND phase = 'switched'
      )) THEN
        RAISE EXCEPTION 'legacy studio writes are closed' USING ERRCODE = '55000';
      END IF;
    END
    $$
    """)

    execute("REVOKE ALL ON FUNCTION platform.assert_legacy_route(bigint) FROM PUBLIC")

    for {function, tables} <- Enum.group_by(@rules, fn {_, rule} -> guard_name(rule) end) do
      {_, rule} = hd(tables)

      execute("""
      CREATE FUNCTION platform.#{function}() RETURNS trigger
      LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
      DECLARE
        old_org bigint;
        new_org bigint;
      BEGIN
        IF TG_OP <> 'INSERT' THEN
          old_org := #{owner(rule, "OLD")};
        END IF;
        IF TG_OP <> 'DELETE' THEN
          new_org := #{owner(rule, "NEW")};
        END IF;

        PERFORM platform.assert_legacy_route(least(old_org, new_org));
        IF old_org IS NOT NULL AND new_org IS NOT NULL AND old_org <> new_org THEN
          PERFORM platform.assert_legacy_route(greatest(old_org, new_org));
        END IF;
        IF TG_OP = 'DELETE' THEN
          RETURN OLD;
        END IF;
        RETURN NEW;
      END
      $$
      """)

      execute("REVOKE ALL ON FUNCTION platform.#{function}() FROM PUBLIC")
    end

    for {table, rule} <- @rules do
      execute("""
      CREATE TRIGGER guard_legacy_route BEFORE INSERT OR UPDATE OR DELETE ON public.#{table}
      FOR EACH ROW EXECUTE FUNCTION platform.#{guard_name(rule)}()
      """)
    end
  end

  def down do
    raise Ecto.MigrationError, message: "retain the write guard while transfer records exist"
  end

  defp guard_name(rule) when rule in ["direct", "optional:organization_id"],
    do: "guard_legacy_direct"

  defp guard_name("delivery"), do: "guard_legacy_delivery"

  defp guard_name("through:" <> path) do
    [parent, key] = String.split(path, ":")
    "guard_legacy_#{parent}_#{key}"
  end

  defp owner(rule, row) when rule in ["direct", "optional:organization_id"],
    do: "#{row}.organization_id"

  defp owner("delivery", row), do: String.replace(@delivery_owner, "__row__", row)

  defp owner("through:notification_deliveries:delivery_id", row) do
    """
    (SELECT #{owner("delivery", "d")} FROM public.notification_deliveries d
      WHERE d.id = #{row}.delivery_id)
    """
  end

  defp owner("through:" <> path, row) do
    [parent, key] = String.split(path, ":")
    "(SELECT p.organization_id FROM public.#{parent} p WHERE p.id = #{row}.#{key})"
  end
end
