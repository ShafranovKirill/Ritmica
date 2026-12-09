defmodule Ritmica.OrganizationTransferData do
  @moduledoc false

  alias Ritmica.{OrganizationStorage, Repo}

  @ownership_file Path.expand("../../priv/organization_storage/tables.tsv", __DIR__)
  @external_resource @ownership_file
  @delivery_owner_file Path.join(Path.dirname(@ownership_file), "legacy_delivery_owner.sql")
  @external_resource @delivery_owner_file
  @legacy_delivery_owner File.read!(@delivery_owner_file)
  @rules @ownership_file
         |> File.read!()
         |> String.split("\n", trim: true)
         |> Enum.flat_map(fn line ->
           case String.split(line, "\t") do
             [table, location, rule] when location in ["studio", "split"] -> [{table, rule}]
             _ -> []
           end
         end)

  def copy_and_verify(organization_id) do
    prefix = OrganizationStorage.studio_prefix(organization_id)

    with {:ok, tables} <- copy_tables(prefix, organization_id),
         {:ok, sequences} <- reset_sequences(prefix),
         {:ok, routes} <- verify_references(prefix, organization_id),
         {:ok, finance} <- verify_finance(prefix, organization_id) do
      {:ok, %{tables: tables, sequences: sequences, route_counts: routes, finance: finance}}
    end
  end

  defp copy_tables(prefix, organization_id) do
    foreign_keys = local_foreign_keys(prefix)
    Enum.each(foreign_keys, &alter_fk(prefix, &1, "DEFERRABLE"))
    Repo.query!("SET CONSTRAINTS ALL DEFERRED")

    for {table, _} <- @rules,
        do: Repo.query!("ALTER TABLE #{prefix}.#{table} DISABLE TRIGGER USER")

    results =
      Enum.reduce_while(@rules, {:ok, %{}}, fn {table, rule}, {:ok, report} ->
        case copy_table(prefix, organization_id, table, rule) do
          {:ok, count} -> {:cont, {:ok, Map.put(report, table, count)}}
          error -> {:halt, error}
        end
      end)

    with {:ok, _} <- results do
      Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")
      Enum.each(foreign_keys, &alter_fk(prefix, &1, "NOT DEFERRABLE"))

      for {table, _} <- @rules,
          do: Repo.query!("ALTER TABLE #{prefix}.#{table} ENABLE TRIGGER USER")
    end

    results
  end

  defp copy_table(prefix, organization_id, table, rule) do
    source = "public.#{table}"
    target = "#{prefix}.#{table}"

    with :ok <- ensure_empty(target),
         {:ok, columns} <- matching_columns(source, target) do
      filter = ownership_filter(rule)
      selection = "SELECT #{columns} FROM #{source} r WHERE #{filter}"
      target_selection = "SELECT #{columns} FROM #{target}"

      %{num_rows: count} =
        Repo.query!("INSERT INTO #{target} (#{columns}) #{selection}", [organization_id])

      # EXCEPT ALL preserves multiplicity, including tables without a primary key.
      # Native SQL comparison preserves NULLs, binary values, timestamp and numeric precision.
      %{rows: [[matches?]]} =
        Repo.query!(
          """
          WITH old_rows AS MATERIALIZED (#{selection}),
               new_rows AS MATERIALIZED (#{target_selection})
          SELECT NOT EXISTS (SELECT * FROM old_rows EXCEPT ALL SELECT * FROM new_rows)
             AND NOT EXISTS (SELECT * FROM new_rows EXCEPT ALL SELECT * FROM old_rows)
          """,
          [organization_id]
        )

      if matches?, do: {:ok, count}, else: {:error, {:row_mismatch, table}}
    end
  end

  defp ensure_empty(target) do
    case Repo.query!("SELECT NOT EXISTS (SELECT FROM #{target})").rows do
      [[true]] -> :ok
      _ -> {:error, {:target_not_empty, target}}
    end
  end

  defp matching_columns(source, target) do
    columns = fn relation ->
      Repo.query!(
        """
        SELECT quote_ident(attname), atttypid, atttypmod
        FROM pg_attribute WHERE attrelid = $1::text::regclass
          AND attnum > 0 AND NOT attisdropped
        ORDER BY attname
        """,
        [relation]
      ).rows
    end

    source_columns = columns.(source)

    case columns.(target) do
      ^source_columns when source_columns != [] ->
        {:ok, Enum.map_join(source_columns, ", ", &hd/1)}

      _ ->
        {:error, {:incompatible_columns, source}}
    end
  end

  defp local_foreign_keys(prefix) do
    Repo.query!(
      """
      SELECT quote_ident(t.relname), quote_ident(c.conname)
      FROM pg_constraint c
      JOIN pg_class t ON t.oid = c.conrelid
      JOIN pg_namespace n ON n.oid = t.relnamespace
      JOIN pg_class p ON p.oid = c.confrelid AND p.relnamespace = n.oid
      WHERE n.nspname = $1 AND c.contype = 'f' AND NOT c.condeferrable
      ORDER BY t.relname, c.conname
      """,
      [prefix]
    ).rows
  end

  defp alter_fk(prefix, [table, constraint], deferrability) do
    Repo.query!("ALTER TABLE #{prefix}.#{table} ALTER CONSTRAINT #{constraint} #{deferrability}")
  end

  defp ownership_filter(rule) when rule in ["direct", "optional:organization_id"],
    do: "r.organization_id = $1"

  defp ownership_filter("delivery"), do: delivery_owner("r") <> " = $1"

  defp ownership_filter("through:notification_deliveries:delivery_id") do
    """
    EXISTS (SELECT 1 FROM public.notification_deliveries d
      WHERE d.id = r.delivery_id AND #{delivery_owner("d")} = $1)
    """
  end

  defp ownership_filter("through:" <> path) do
    [parent, key] = String.split(path, ":")

    """
    EXISTS (SELECT 1 FROM public.#{parent} p WHERE p.id = r.#{key} AND p.organization_id = $1)
    """
  end

  defp delivery_owner(row), do: String.replace(@legacy_delivery_owner, "__row__", row)

  defp reset_sequences(prefix) do
    sequences =
      Repo.query!(
        """
        SELECT quote_ident(s.relname), quote_ident(t.relname), quote_ident(a.attname),
               seq.seqstart, seq.seqmax
        FROM pg_class s
        JOIN pg_namespace n ON n.oid = s.relnamespace
        JOIN pg_sequence seq ON seq.seqrelid = s.oid
        LEFT JOIN pg_depend d ON d.classid = 'pg_class'::regclass AND d.objid = s.oid
          AND d.refclassid = 'pg_class'::regclass AND d.deptype IN ('a', 'i')
        LEFT JOIN pg_class t ON t.oid = d.refobjid
        LEFT JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = d.refobjsubid
        WHERE n.nspname = $1
        ORDER BY s.relname
        """,
        [prefix]
      ).rows

    Enum.reduce_while(sequences, {:ok, %{}}, fn sequence, {:ok, report} ->
      case reset_sequence(prefix, sequence) do
        {:ok, name, next} -> {:cont, {:ok, Map.put(report, name, next)}}
        error -> {:halt, error}
      end
    end)
  end

  defp reset_sequence(prefix, ["public_catalog_revision_seq", nil, nil, start, limit]) do
    reset_sequence(prefix, [
      "public_catalog_revision_seq",
      "public_catalog_revisions",
      "revision",
      start,
      limit
    ])
  end

  defp reset_sequence(_, [name, nil, nil, _, _]), do: {:error, {:unmapped_sequence, name}}

  defp reset_sequence(prefix, [name, table, column, start, limit]) do
    %{rows: [[max_value]]} = Repo.query!("SELECT max(#{column}) FROM #{prefix}.#{table}")
    next = if max_value, do: max(max_value + 1, start), else: start

    if next <= limit do
      Repo.query!("ALTER SEQUENCE #{prefix}.#{name} RESTART WITH #{next}")
      {:ok, name, next}
    else
      {:error, {:sequence_exhausted, name}}
    end
  end

  @doc false
  def verify_current(organization_id) do
    verify_references(OrganizationStorage.studio_prefix(organization_id), organization_id)
  end

  defp verify_finance(prefix, organization_id) do
    source = financial_totals("public", organization_id)

    if financial_totals(prefix, organization_id) == source do
      {:ok, source}
    else
      {:error, :financial_totals_mismatch}
    end
  end

  defp financial_totals(prefix, organization_id) do
    Repo.query!(
      """
      WITH amounts AS (
        SELECT p.currency, p.status, 'attempts' AS kind, p.amount_minor
        FROM #{prefix}.payment_attempts p WHERE p.organization_id = $1
        UNION ALL
        SELECT p.currency, r.status, 'refunds', r.amount_minor
        FROM #{prefix}.payment_refunds r JOIN #{prefix}.payment_attempts p ON p.id = r.attempt_id
        WHERE r.organization_id = $1
        UNION ALL
        SELECT p.currency, CASE WHEN s.active THEN 'active' ELSE 'inactive' END, 'shares', s.amount_minor
        FROM #{prefix}.payment_shares s JOIN #{prefix}.payment_attempts p ON p.id = s.attempt_id
        WHERE s.organization_id = $1
        UNION ALL
        SELECT c.currency, c.kind, 'cash', c.amount_minor
        FROM #{prefix}.cash_entries c WHERE c.organization_id = $1
      )
      SELECT currency, kind, status, count(*), sum(amount_minor)::text
      FROM amounts GROUP BY currency, kind, status ORDER BY currency, kind, status
      """,
      [organization_id]
    ).rows
  end

  defp verify_references(prefix, organization_id) do
    %{rows: [[payments, stores, calendars, attempts, deliveries, dangling]]} =
      Repo.query!(
        """
        SELECT
          (SELECT count(*) FROM platform.payment_routes WHERE organization_id = $1),
          (SELECT count(*) FROM platform.payment_store_routes WHERE organization_id = $1),
          (SELECT count(*) FROM platform.calendar_link_routes WHERE organization_id = $1),
          (SELECT count(*) FROM platform.client_attempt_routes WHERE organization_id = $1),
          (SELECT count(*) FROM platform.legacy_email_delivery_routes WHERE organization_id = $1),
          EXISTS (
            SELECT FROM platform.payment_routes r WHERE r.organization_id = $1
              AND NOT EXISTS (SELECT FROM #{prefix}.payment_attempts p WHERE p.id = r.attempt_id AND p.reference = r.reference AND p.store_id IS NOT DISTINCT FROM r.store_id)
            UNION ALL
            SELECT FROM platform.payment_store_routes r WHERE r.organization_id = $1
              AND NOT EXISTS (SELECT FROM #{prefix}.payment_stores s WHERE s.id = r.store_id)
            UNION ALL
            SELECT FROM platform.calendar_link_routes r WHERE r.organization_id = $1
              AND NOT EXISTS (SELECT FROM #{prefix}.calendar_links l WHERE l.id = r.link_id AND l.token_hash = r.token_hash)
            UNION ALL
            SELECT FROM platform.client_attempt_routes r WHERE r.organization_id = $1
              AND NOT EXISTS (SELECT FROM #{prefix}.client_attempts a WHERE a.id = r.attempt_id)
            UNION ALL
            SELECT FROM platform.legacy_email_delivery_routes r WHERE r.organization_id = $1
              AND NOT EXISTS (SELECT FROM #{prefix}.notification_deliveries d WHERE d.id = r.delivery_id)
            UNION ALL
            SELECT FROM #{prefix}.payment_attempts p
            WHERE NOT EXISTS (SELECT FROM platform.payment_routes r WHERE r.organization_id = $1
              AND r.attempt_id = p.id AND r.reference = p.reference)
            UNION ALL
            SELECT FROM #{prefix}.payment_stores s
            WHERE NOT EXISTS (SELECT FROM platform.payment_store_routes r WHERE r.organization_id = $1
              AND r.store_id = s.id AND r.webhook_token = s.webhook_token)
            UNION ALL
            SELECT FROM #{prefix}.calendar_links l
            WHERE NOT EXISTS (SELECT FROM platform.calendar_link_routes r WHERE r.organization_id = $1
              AND r.link_id = l.id AND r.token_hash = l.token_hash)
            UNION ALL
            SELECT FROM #{prefix}.client_attempts a
            WHERE NOT EXISTS (SELECT FROM platform.client_attempt_routes r WHERE r.organization_id = $1
              AND r.attempt_id = a.id AND r.state = a.state)
          )
        """,
        [organization_id]
      )

    if dangling do
      {:error, :dangling_platform_route}
    else
      {:ok,
       %{
         payments: payments,
         stores: stores,
         calendars: calendars,
         attempts: attempts,
         deliveries: deliveries
       }}
    end
  end
end
