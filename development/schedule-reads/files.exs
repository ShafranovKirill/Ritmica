defmodule Ritmica.FileCheck do
  @moduledoc "Trusted, read-only operator probe. Run one company and one stream per call."
  import Ecto.Query
  alias Ritmica.{OrganizationStorage, Repo}
  alias Ritmica.Media.{Asset, Storage}
  alias Ritmica.Publication.{Media, Page, Version}

  @limit 20
  def page(org, stream, after_id \\ nil)
      when stream in [:staff, :forms, :versions, :reports, :exchange] do
    initial = %{organization_id: org, stream: stream, complete: false, next: after_id}

    with {:ok, rows} <-
           OrganizationStorage.run(org, fn ->
             # Staff metadata lives in public even when the studio schema is offline.
             if stream == :staff do
               Repo.exists?(from(p in Page, where: p.organization_id == ^org),
                 timeout: 3000,
                 log: false
               )
             end

             q = query(org, stream)
             q = if after_id, do: where(q, [r], r.id > ^after_id), else: q

             {:ok,
              Repo.all(from(r in q, order_by: r.id, limit: @limit + 1), timeout: 3000, log: false)}
           end) do
      {batch, more} = Enum.split(rows, @limit)
      deadline = Storage.deadline()

      configured =
        stream != :staff or (Storage.configured?() and Storage.check_bucket(deadline) == :ok)

      stats =
        Enum.reduce(batch, %{}, fn row, acc -> check(stream, row, acc, deadline, configured) end)

      known = configured and not Enum.any?(stats, fn {{_, state}, _} -> state == :unknown end)

      Map.merge(initial, %{
        complete: known and more == [],
        checked: length(batch),
        stats: stats,
        next: if(more != [], do: List.last(batch).id),
        page_known: known
      })
    else
      _ -> Map.put(initial, :error, :route_unavailable)
    end
  rescue
    _ ->
      %{
        organization_id: org,
        stream: stream,
        complete: false,
        next: after_id,
        error: :check_unavailable
      }
  end

  defp query(org, :reports) do
    from(f in Ritmica.Reports.Exports,
      where: f.organization_id == ^org,
      select: %{
        id: f.id,
        kind: f.status,
        size: fragment("octet_length(?)", f.content),
        expired: fragment("? <= statement_timestamp()", f.expires_at),
        age:
          fragment(
            "extract(epoch from statement_timestamp() - ? + interval '7 days')::bigint",
            f.expires_at
          )
      }
    )
  end

  defp query(org, :exchange) do
    from(f in Ritmica.DataExchange.Record,
      where: f.organization_id == ^org and f.operation == :export,
      select: %{
        id: f.id,
        kind: f.kind,
        size: fragment("octet_length(?)", f.content),
        expired: false,
        age: fragment("extract(epoch from statement_timestamp() - ?)::bigint", f.inserted_at)
      }
    )
  end

  defp query(org, :staff) do
    from(a in Asset,
      as: :asset,
      where: a.organization_id == ^org,
      select: %{
        id: a.id,
        status: a.status,
        staging: a.staging_key,
        original: a.source_key,
        variants: a.variants,
        age: fragment("extract(epoch from statement_timestamp() - ?)::bigint", a.updated_at),
        first:
          not exists(
            from(b in Asset,
              where:
                b.organization_id == ^org and b.source_key == parent_as(:asset).source_key and
                  b.id < parent_as(:asset).id,
              select: 1
            )
          )
      }
    )
  end

  defp query(org, :forms) do
    from(m in Media,
      join: p in Page,
      on: p.id == m.form_id,
      where: p.organization_id == ^org,
      select: %{
        id: m.id,
        kind: m.kind,
        unattached: is_nil(m.attached_at),
        age: fragment("extract(epoch from statement_timestamp() - ?)::bigint", m.inserted_at),
        sizes: %{
          original: fragment("octet_length(?)", m.original),
          small: fragment("octet_length(?)", m.small),
          medium: fragment("octet_length(?)", m.medium),
          large: fragment("octet_length(?)", m.large),
          band: fragment("octet_length(?)", m.band)
        }
      }
    )
  end

  defp query(org, :versions) do
    from(v in Version,
      join: p in Page,
      on: p.id == v.form_id and p.organization_id == v.organization_id,
      where: v.organization_id == ^org,
      left_join: m in Media,
      on:
        m.form_id == p.id and
          fragment(
            "?::text = (? #>> ARRAY['theme','media',?::text,'id'])",
            m.id,
            v.content,
            m.kind
          ),
      group_by: [v.id, v.content, p.version_id],
      select: %{
        id: v.id,
        active: p.version_id == v.id,
        refs: fragment("? #> '{theme,media}'", v.content),
        valid: fragment("array_agg(?)", m.kind)
      }
    )
  end

  defp check(stream, row, acc, _, _) when stream in [:reports, :exchange] do
    add(acc, row.kind, if(row.expired, do: :expired, else: :stored), row.size || 0, row.age)
  end

  defp check(:versions, row, acc, _, _) do
    scope = if row.active, do: :published, else: :history

    Enum.reduce(row.refs || %{}, acc, fn {kind, _}, out ->
      add(out, scope, if(kind in row.valid, do: :present, else: :missing))
    end)
  end

  defp check(:forms, row, acc, _, _) do
    acc = expired(acc, :unattached, row.unattached, row.age)
    fields = if row.kind == "logo", do: [:original, :small], else: Map.keys(row.sizes)

    Enum.reduce(fields, acc, fn field, out ->
      size = row.sizes[field] || 0
      add(out, {row.kind, field}, if(size > 0, do: :present, else: :missing), size)
    end)
  end

  defp check(:staff, row, acc, deadline, configured) do
    acc = expired(acc, :upload, row.status in [:uploading, :uploaded], row.age)

    items = [
      staging: row.staging,
      original: row.first && row.status != :uploading && row.original
    ]

    Enum.reduce(items ++ [admin: "admin", client: "client"], acc, fn
      {_, key}, out when key in [nil, false] ->
        out

      {kind, name}, out when kind in [:admin, :client] ->
        case row.variants[name] do
          %{"key" => key} -> head(out, kind, key, deadline, configured)
          _ when row.status == :ready -> add(out, kind, :missing)
          _ -> out
        end

      {kind, key}, out ->
        head(out, kind, key, deadline, configured)
    end)
  end

  defp expired(acc, kind, true, age),
    do: add(acc, kind, if(age > 86400, do: :expired, else: :recent), 0, age)

  defp expired(acc, _, _, _), do: acc

  defp head(acc, kind, key, deadline, configured) do
    case configured && Storage.head(key, deadline) do
      {:ok, %{size: n}} when is_integer(n) and n >= 0 -> add(acc, kind, :present, n)
      {:error, :not_found} -> add(acc, kind, :missing)
      _ -> add(acc, kind, :unknown)
    end
  catch
    _, _ -> add(acc, kind, :unknown)
  end

  defp add(acc, kind, state, size \\ 0, age \\ 0) do
    Map.update(acc, {kind, state}, %{count: 1, bytes: size, oldest_seconds: age}, fn stat ->
      %{
        stat
        | count: stat.count + 1,
          bytes: stat.bytes + size,
          oldest_seconds: max(age, stat.oldest_seconds)
      }
    end)
  end
end
