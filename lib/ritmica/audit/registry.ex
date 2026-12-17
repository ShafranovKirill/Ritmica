defmodule Ritmica.Audit.Registry do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Repo, Scheduling, Catalog}

  alias Ritmica.OrganizationStorage
  @page_size 100

  # The prefix comes only from the locked, authorized route in Audit.registry/5.
  def options(context, filters, offset) do
    prefix = OrganizationStorage.prefix(context)
    org = context.organization_id
    {types, actors} = facets(prefix, org)
    {subjects, more?} = subjects(prefix, org, filters, offset)

    %{
      types: types,
      actors: actors,
      subjects: subjects,
      previous: if(offset > 0, do: max(0, offset - @page_size)),
      next: if(more?, do: offset + @page_size)
    }
  end

  # Seek to the next distinct index key, skipping all events of the previous
  # actor/type. Table, expression and condition are internal SQL constants.
  defp keys(table, column, condition) do
    """
    WITH RECURSIVE keys(value) AS (
      (SELECT #{column} FROM #{table}
       WHERE organization_id=$1 AND #{column} IS NOT NULL AND #{condition}
       ORDER BY 1 LIMIT 1)
      UNION ALL
      SELECT step.value FROM keys k
      CROSS JOIN LATERAL (
        SELECT #{column} AS value FROM #{table}
        WHERE organization_id=$1 AND #{column} > k.value AND #{condition}
        ORDER BY 1 LIMIT 1
      ) step
    )
    SELECT value FROM keys
    """
  end

  defp facets(prefix, org) do
    audit = "#{prefix}.audit_events"
    visits = "#{prefix}.booking_events"
    visible = "action <> 'visit.comment_undo'"

    sql = """
    WITH types AS (#{keys(audit, "subject_type", visible)}),
         authors AS (#{keys(audit, "actor_id", visible)}),
         visitors AS (#{keys(visits, "history_actor_id", "TRUE")}),
         sources AS (#{keys(audit, "initiator", "actor_id IS NULL AND " <> visible)}),
         origins AS (#{keys(visits, "coalesce(audit_initiator, initiative)", "history_actor_id IS NULL")})
    SELECT value, NULL::bigint, NULL::text, NULL::text FROM types
    UNION ALL SELECT 'booking', NULL, NULL, NULL WHERE EXISTS
      (SELECT FROM #{visits} WHERE organization_id=$1)
    UNION ALL SELECT NULL, ids.value, a.name, NULL
      FROM (SELECT value FROM authors UNION SELECT value FROM visitors) ids
      LEFT JOIN public.accounts a ON a.id=ids.value
    UNION ALL SELECT NULL, NULL, NULL, value
      FROM (SELECT value FROM sources UNION SELECT value FROM origins) anonymous
    """

    {types, actors} =
      Enum.split_with(Repo.query!(sql, [org]).rows, fn [type | _] -> not is_nil(type) end)

    {Enum.uniq(Enum.map(types, &hd/1)),
     Enum.map(actors, fn [_, id, name, source] -> {id, name, source} end)}
  end

  # Limit each ordered index stream before combining them. Booking IDs can
  # occur in both journals. String keys remain separate from numeric IDs.
  defp subjects(prefix, org, %{subject_type: type} = filters, offset) do
    visit_ids =
      if type == "booking" do
        """
        UNION
        (SELECT DISTINCT booking_id AS id, NULL::varchar AS key FROM #{prefix}.booking_events
         WHERE organization_id=$1 ORDER BY id DESC LIMIT $3)
        """
      else
        ""
      end

    sql = """
    WITH choices AS (
      (SELECT DISTINCT subject_id AS id, NULL::varchar AS key FROM #{prefix}.audit_events
       WHERE organization_id=$1 AND subject_type=$2 AND subject_id IS NOT NULL
         AND action <> 'visit.comment_undo' ORDER BY id DESC LIMIT $3)
      #{visit_ids}
      UNION ALL
      (SELECT DISTINCT NULL::bigint AS id, subject_key AS key FROM #{prefix}.audit_events
       WHERE organization_id=$1 AND subject_type=$2 AND subject_key IS NOT NULL
         AND subject_id IS NULL AND action <> 'visit.comment_undo' ORDER BY key LIMIT $3)
    )
    SELECT id,key FROM choices ORDER BY id DESC NULLS LAST,key LIMIT $4 OFFSET $5
    """

    limit = @page_size + 1
    rows = Repo.query!(sql, [org, type, offset + limit, limit, offset]).rows
    values = Enum.take(rows, @page_size)
    selected = [filters[:subject], filters[:subject_key]]

    values =
      if selected != [nil, nil] and selected not in values and
           selected?(prefix, org, type, selected), do: [selected | values], else: values

    {Enum.map(values, fn [id, key] -> {type, id, key} end), length(rows) > @page_size}
  end

  defp subjects(_, _, _, _), do: {[], false}

  defp selected?(prefix, org, type, [id, key]) do
    query =
      from(e in Ritmica.Audit,
        where:
          e.organization_id == ^org and e.subject_type == ^type and
            e.action != "visit.comment_undo"
      )

    query =
      if id,
        do: where(query, [e], e.subject_id == ^id),
        else: where(query, [e], e.subject_key == ^key)

    Repo.exists?(query, prefix: prefix) or
      (type == "booking" and is_integer(id) and
         Repo.exists?(
           from(e in Scheduling.Event,
             where: e.organization_id == ^org and e.booking_id == ^id
           ),
           prefix: prefix
         ))
  end

  @named %{
    "class_series" => Scheduling.Series,
    "service" => Catalog.Service,
    "category" => Catalog.Category,
    "performer" => Catalog.Performer,
    "space" => Ritmica.Spaces.Space,
    "customer" => Ritmica.Customers.Customer,
    "benefit_type" => Ritmica.BenefitTypes.Type,
    "branch" => Ritmica.Organizations.Branch
  }

  def names(subjects, org, opts) do
    subjects
    |> Enum.filter(fn {_, id, _} -> is_integer(id) end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.flat_map(fn {type, ids} ->
      case name_query(type, org, Enum.uniq(ids)) do
        nil -> []
        query -> Enum.map(Repo.all(query, opts), fn {id, name} -> {{type, id}, name} end)
      end
    end)
    |> Map.new()
  end

  defp name_query(type, org, ids) when type in ["class_session", "booking"] do
    schema = if type == "booking", do: Scheduling.Booking, else: Scheduling.Session

    from(r in schema,
      join: s in Catalog.Service,
      on: s.organization_id == r.organization_id and s.id == r.service_id,
      where: r.organization_id == ^org and r.id in ^ids,
      select: {r.id, {s.name, r.starts_at}}
    )
  end

  defp name_query(type, org, ids) do
    if schema = @named[type] do
      from(r in schema, where: r.organization_id == ^org and r.id in ^ids, select: {r.id, r.name})
    end
  end
end
