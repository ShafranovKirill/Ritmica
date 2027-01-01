defmodule Ritmica.CRM.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.CRM.{Audience, Segment, Segments}

  @orders %{
    segment_customers: [{:target_id, :asc, :last}],
    segment_customers_by_name: [{:name, :asc, :last}, {:target_id, :asc, :last}],
    segment_customers_newest: [{:target_id, :desc, :last}]
  }

  @impl true
  def definitions do
    profile = %{
      consumer: :segment_members,
      limits: :screen,
      archive: :enabled,
      denial_test: "test/growth/relations_test.exs",
      budget: 1
    }

    questions =
      for {key, order} <- @orders do
        %{
          key: key,
          version: 2,
          from: :segment,
          to: :customer,
          scope: :company,
          policy: :crm,
          lifecycle: :enabled,
          cardinality: :many_to_many,
          identity: :target,
          sources: [:rule, :snapshot],
          projection: :customer,
          ordering: order,
          traversal: :versioned,
          filters: [:name],
          definition: "lib/ritmica/crm/relations.ex",
          operations: %{page: profile, count: profile}
        }
      end

    directory = %{
      key: :company_segments,
      version: 1,
      from: :company,
      to: :segment,
      scope: :company,
      policy: :crm,
      lifecycle: :visible,
      cardinality: :one_to_many,
      identity: :target,
      sources: [:direct],
      projection: :summary,
      ordering: [{:name, :asc, :last}, {:target_id, :asc, :last}],
      traversal: :live,
      definition: "lib/ritmica/crm/relations.ex",
      operations: %{page: %{profile | consumer: :segment_directory, archive: :visible}}
    }

    ledger =
      for {key, from, to} <- [
            {:customer_bonuses, :customer, :bonus_entry},
            {:discount_rules, :company, :discount},
            {:visit_bonus, :booking, :bonus_entry}
          ] do
        %{
          directory
          | key: key,
            version: 2,
            from: from,
            to: to,
            projection: :reference,
            ordering: [{:position, :asc, :last}, {:target_id, :asc, :last}],
            operations: %{page: %{profile | consumer: key, archive: :visible}}
        }
      end

    %{
      types: %{
        booking: :bigint,
        bonus_entry: :bigint,
        discount: :bigint,
        company: :bigint,
        segment: :bigint,
        customer: :bigint
      },
      scopes: [:company],
      policies: [:crm],
      lifecycles: [:enabled, :visible],
      projections: %{
        reference: %{position: :integer},
        summary: %{name: :string, enabled: :boolean, count: :integer},
        customer: %{name: :string}
      },
      filters: %{name: %{type: :string, default: ""}},
      limits: %{
        screen: %{
          page_default: 30,
          page_max: 100,
          sources_max: 100,
          group_default: 20,
          group_max: 20,
          items_max: 2000,
          string_bytes: 4096,
          token_bytes: 8192
        }
      },
      questions: ledger ++ [directory | questions]
    }
    |> Ritmica.RelationRead.preloaded()
  end

  @impl true
  defdelegate authorize_projection(grant, request), to: Ritmica.RelationRead

  @impl true
  defdelegate projection_before?(key, left, right), to: Ritmica.RelationRead

  @impl true
  def read(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)

  def read(%{cursor_scope: %{actor: actor, company: org, channel: :panel}}, %{
        key: {:crm, :company_segments},
        operation: {:page, {:company, org}, n, pos}
      })
      when is_integer(actor) do
    with {:ok, dir} <- Segments.segment_directory(actor, org) do
      rows =
        dir.segments
        |> Enum.sort_by(&[&1.name, &1.id])
        |> Enum.drop_while(&(pos != nil and [&1.name, &1.id] <= pos.values))

      {head, tail} = Enum.split(Enum.take(rows, n + 1), n)

      next =
        if tail != [] do
          last = List.last(head)
          [last.name, last.id]
        end

      {:ok, %{origin: %{kind: :direct}, items: summaries(head, dir.counts), next: next}}
    end
  end

  def read(%{cursor_scope: %{actor: actor, company: org, channel: :panel}}, %{
        key: {:crm, key},
        operation: op,
        filters: %{name: name}
      })
      when is_integer(actor) and is_map_key(@orders, key) and is_binary(name) and
             ((tuple_size(op) == 4 and elem(op, 0) == :page) or
                (tuple_size(op) == 2 and elem(op, 0) == :count)) and
             elem(elem(op, 1), 0) == :segment and tuple_size(elem(op, 1)) == 2 do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      {:segment, id} = elem(op, 1)
      # The writer holds FOR UPDATE while replacing the entire membership.
      segment =
        Repo.one(
          from(s in Segment,
            where: s.organization_id == ^org and s.id == ^id and s.enabled,
            lock: "FOR SHARE"
          )
        )

      with %Segment{} <- segment,
           {:ok, base} <- Audience.audience(member, segment.criteria),
           {:ok, origin} <- origin(segment),
           {:ok, query} <- filter_name(Segments.members(member, segment, base), name) do
        answer(exclude(query, :order_by), key, op, origin)
      else
        nil -> {:error, :not_found}
        {:error, :invalid_criteria} -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def read(_, _), do: {:error, :forbidden}

  def summaries(segments, counts) do
    for segment <- segments do
      fields = Map.take(segment, [:name, :enabled])

      fields =
        case Map.fetch(counts, segment.id) do
          {:ok, count} -> Map.put(fields, :count, count)
          :error -> fields
        end

      %{target: {:segment, segment.id}, fields: fields}
    end
  end

  def origin(%{calculated_at: nil}), do: {:ok, %{kind: :rule}}

  def origin(%{calculated_at: %DateTime{} = time, snapshot_revision: revision})
      when is_binary(revision) do
    {:ok, %{kind: :snapshot, calculated_at: time, revision: revision}}
  end

  def origin(_), do: {:error, :unavailable}

  defp filter_name(query, ""), do: {:ok, query}

  defp filter_name(query, name) do
    if Ritmica.TextValidation.valid_text?(name, 160),
      do: {:ok, Audience.matching_name(query, name)},
      else: {:error, :invalid_input}
  end

  defp answer(query, _, {:count, _}, origin),
    do: {:ok, %{value: Repo.aggregate(query, :count), origin: origin}}

  defp answer(query, key, {:page, _, limit, pos}, origin) do
    ordered = order(query, key, pos && pos.values)
    rows = Repo.all(from(c in ordered, limit: ^(limit + 1), select: {c.id, c.name}))
    {head, tail} = Enum.split(rows, limit)

    next =
      if tail != [] do
        {id, name} = List.last(head)
        if key == :segment_customers_by_name, do: [name, id], else: [id]
      end

    items = for {id, name} <- head, do: %{target: {:customer, id}, fields: %{name: name}}
    {:ok, %{origin: origin, items: items, next: next}}
  end

  defp order(q, :segment_customers_by_name, pos) do
    q = order_by(q, [c], [c.name, c.id])

    case pos do
      nil -> q
      [name, id] -> where(q, [c], c.name > ^name or (c.name == ^name and c.id > ^id))
    end
  end

  defp order(q, :segment_customers_newest, pos) do
    q = order_by(q, [c], desc: c.id)
    if pos, do: where(q, [c], c.id < ^hd(pos)), else: q
  end

  defp order(q, :segment_customers, pos) do
    q = order_by(q, [c], c.id)
    if pos, do: where(q, [c], c.id > ^hd(pos)), else: q
  end
end

defmodule Ritmica.CRM.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [crm: Ritmica.CRM.Relations],
    cursor: Ritmica.RelationCursor
end
