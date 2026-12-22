defmodule Ritmica.Operations.Coverage do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo

  def start do
    {expected, upper} =
      Repo.one(
        from(r in "organization_routes",
          prefix: "platform",
          select: {count(r.organization_id), max(r.organization_id)}
        )
      )

    %{expected: expected, upper: upper || 0, cursor: 0, rows: %{}}
  end

  def page(scan, size, read) when size in 1..100 do
    ids =
      Repo.all(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.organization_id > ^scan.cursor and r.organization_id <= ^scan.upper,
          order_by: r.organization_id,
          limit: ^size,
          select: r.organization_id
        )
      )

    rows = Enum.reduce(ids, scan.rows, fn id, acc -> Map.put(acc, id, read.(id)) end)
    next = %{scan | rows: rows, cursor: List.last(ids, scan.cursor)}

    if length(ids) < size or next.cursor == scan.upper,
      do: {:done, finish(next)},
      else: {:more, next}
  end

  # Compare all observed routes at one statement boundary. Only discrepancies
  # cross back from PostgreSQL. Never reuse a prefix from a previous page.
  defp finish(scan) do
    stamps =
      for {id, result} <- scan.rows do
        case result do
          {:ok, row} -> {id, Atom.to_string(row.source), row.schema_version}
          {:error, _} -> {id, nil, nil}
        end
      end

    params = for i <- 0..2, do: Enum.map(stamps, &elem(&1, i))

    changes =
      Repo.query!(
        """
        SELECT coalesce(r.organization_id, s.id),
          CASE WHEN s.id IS NULL THEN 'created'
               WHEN r.organization_id IS NULL THEN 'removed'
               ELSE 'changed' END
        FROM platform.organization_routes r
        FULL JOIN unnest($1::bigint[], $2::text[], $3::bigint[]) AS s(id, source, version)
          ON r.organization_id = s.id
        WHERE s.id IS NULL OR r.organization_id IS NULL OR
          (s.source IS NOT NULL AND (s.source, s.version) IS DISTINCT FROM (r.source, r.schema_version))
        """,
        params
      ).rows

    rows =
      Enum.reduce(changes, scan.rows, fn [id, reason], acc ->
        Map.put(acc, id, {:error, reason})
      end)

    errors = for {id, {:error, reason}} <- rows, into: %{}, do: {id, reason}
    verified = for {_, {:ok, row}} <- rows, do: row
    expected = max(scan.expected, map_size(rows))
    checked = length(verified)

    coverage = %{
      expected: expected,
      checked: checked,
      skipped: expected - checked,
      upper_id: scan.upper,
      errors: errors,
      missing_before_read: expected - map_size(rows),
      complete: checked == expected and scan.expected == expected,
      routes: Map.new(verified, &{&1.organization_id, {&1.source, &1.schema_version}})
    }

    {coverage, verified}
  end
end
