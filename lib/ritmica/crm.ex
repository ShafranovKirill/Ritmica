defmodule Ritmica.CRM do
  @moduledoc "Customer classification, saved audiences, and booking-linked loyalty."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Customers, Repo}
  alias Ritmica.CRM.Sources.Service
  alias Ritmica.CRM.{BonusEntry, Category, Discount, Segment}
  require Ritmica.Search
  alias Ritmica.VisitFacts

  alias Ritmica.CRM.{Lifecycle, RelationDirectory}
  alias Ritmica.RelationRead

  def statuses(actor, org, ids) when is_list(ids) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      {:ok, Lifecycle.lookup(member, ids)}
    end)
  end

  def categories(actor, org) do
    Access.run_in_block(actor, org, :crm, :crm, fn _ ->
      {:ok, Repo.all(from(c in Category, where: c.organization_id == ^org, order_by: c.name))}
    end)
  end

  def category_page(actor, org, page) do
    Access.run_in_block(actor, org, :crm, :crm, fn _ ->
      query = from(c in Category, where: c.organization_id == ^org, order_by: [c.name, c.id])
      {:ok, Ritmica.ListPage.read(query, page)}
    end)
  end

  def save_category(actor, org, name) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      changeset = Category.changeset(%Category{organization_id: org}, %{name: name})

      if changeset.valid? do
        Repo.insert(changeset,
          conflict_target: [:organization_id, :name],
          on_conflict: [set: [name: get_field(changeset, :name)]],
          returning: true
        )
      else
        {:error, :invalid_name}
      end
    end)
  end

  def write_category(actor, org, category_id, name, description) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      with {:ok, category} <- category_for_write(org, category_id) do
        category
        |> Category.changeset(%{name: name, description: description})
        |> Repo.insert_or_update()
      end
    end)
  end

  defp category_for_write(org, nil), do: {:ok, %Category{organization_id: org}}

  defp category_for_write(org, id) when id in 1..9_223_372_036_854_775_807 do
    from(c in Category, where: c.organization_id == ^org and c.id == ^id, lock: "FOR UPDATE")
    |> Repo.one()
    |> Access.found()
  end

  defp category_for_write(_, _), do: {:error, :not_found}

  def delete_category(actor, org, id) when is_integer(id) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      with {:ok, category} <- category_for_write(org, id) do
        Customers.clear_category(org, id)
        Repo.delete(category)
      end
    end)
  end

  def category_name(actor, org, id) do
    Access.run_in_block(actor, org, :crm, :crm, fn _ ->
      Access.found(
        Repo.one(
          from(c in Category, where: c.organization_id == ^org and c.id == ^id, select: c.name)
        )
      )
    end)
  end

  def category_search(actor, org, name, page) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      category_rows(member, %{"name" => name}, page)
    end)
  end

  def category_members(actor, org, id, page, search) when id in 1..9_223_372_036_854_775_807 do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      filters =
        case search do
          nil -> %{"category_id" => id}
          {:members, name} -> %{"category_id" => id, "name" => name}
          name -> %{"name" => name}
        end

      with {:ok, category} <- Access.found(Repo.get_by(Category, organization_id: org, id: id)),
           {:ok, members} <- category_rows(member, filters, page) do
        {:ok, %{category: category, members: members}}
      end
    end)
  end

  def category_members(_, _, _, _, _), do: {:error, :invalid_filters}

  defp category_rows(member, filters, page) do
    with {:ok, query} <- audience(member, filters) do
      rows =
        from(c in exclude(query, :order_by),
          left_join: group in Category,
          on: group.id == c.category_id and group.organization_id == c.organization_id,
          order_by: [c.name, c.id],
          select: %{
            id: c.id,
            name: c.name,
            branch_id: c.branch_id,
            category_id: c.category_id,
            category_name: group.name
          }
        )

      result = Ritmica.ListPage.read(rows, page)

      case filters do
        %{"category_id" => id} ->
          with :ok <- Customers.verify_members(id, result.rows),
               do: {:ok, Lifecycle.page(result, member)}

        _ ->
          {:ok, Lifecycle.page(result, member)}
      end
    end
  end

  def assign_category(actor, org, customer_id, expected, category_id)
      when is_integer(customer_id) and (is_nil(category_id) or is_integer(category_id)) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with :ok <- staff_manager(member),
           :ok <- category_exists(org, category_id),
           {:ok, customer} <-
             Access.found(
               Repo.one(
                 from(c in Customers.scoped_customers(member),
                   where: c.id == ^customer_id,
                   lock: "FOR UPDATE"
                 )
               )
             ),
           :ok <- Customers.verify_category(customer),
           true <- customer.category_id == expected,
           {:ok, _} <- Repo.update(change(customer, category_id: category_id)),
           {:ok, _} <- Audit.record(actor, org, "customer.classified", customer.id) do
        {:ok, customer.id}
      else
        false -> {:error, :category_changed}
        error -> error
      end
    end)
  end

  def assign_category(_, _, _, _, _), do: {:error, :not_found}

  def set_category(actor, org, customer_id, category_id)
      when is_integer(category_id) or is_nil(category_id) do
    classify_fields(actor, org, customer_id, %{category_id: category_id})
  end

  def tags(actor, org, customer_id) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      result =
        Repo.one(
          from(c in Customers.scoped_customers(member),
            where: c.id == ^customer_id,
            select: fragment("COALESCE(to_jsonb(?) -> 'tags', '[]'::jsonb)", c)
          )
        )

      Access.found(result)
    end)
  end

  def set_tags(actor, org, customer_id, tags) when is_list(tags) and length(tags) <= 40 do
    if Enum.all?(tags, &valid_text?(&1, 60)) do
      classify_fields(actor, org, customer_id, %{tags: Enum.uniq(Enum.map(tags, &String.trim/1))})
    else
      {:error, :invalid_tags}
    end
  end

  def set_tags(_, _, _, _), do: {:error, :invalid_tags}

  defp classify_fields(actor, org, customer_id, attrs) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with :ok <- staff_manager(member),
           {:ok, customer} <- Customers.scoped_customer(member, customer_id),
           :ok <- category_exists(org, attrs[:category_id]),
           {:ok, _} <-
             Repo.update(
               Enum.reduce(attrs, change(customer), fn {key, value}, cs ->
                 force_change(cs, key, value)
               end)
             ),
           {:ok, _} <- Audit.record(actor, org, "customer.classified", customer.id) do
        {:ok, customer.id}
      end
    end)
  end

  def search(actor, org, criteria) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, query} <- audience(member, criteria) do
        {:ok,
         Lifecycle.decorate(
           member,
           Enum.map(Repo.all(query), &Customers.visible_customer(&1, member))
         )}
      end
    end)
  end

  def search_page(actor, org, criteria, cursor, sort)
      when sort in [:id, :newest, :name] and is_integer(cursor) and
             cursor in 0..9_223_372_036_854_775_807 do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, query} <- audience(member, criteria) do
        {:ok,
         Customers.customer_page(query, member, Ritmica.ListPage.size(), cursor, sort)
         |> Lifecycle.page(member)}
      end
    end)
  end

  def search_page(_, _, _, _, _), do: {:error, :invalid_filters}

  def save_segment(actor, org, name, criteria) do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with {:ok, _} <- audience(member, criteria),
           changeset =
             Segment.changeset(%Segment{organization_id: org}, %{name: name, criteria: criteria}),
           true <- changeset.valid? do
        Repo.insert(changeset,
          conflict_target: [:organization_id, :name],
          on_conflict: [set: [criteria: criteria, calculated_at: nil, enabled: true]],
          returning: true
        )
      else
        false -> {:error, :invalid_name}
        error -> error
      end
    end)
  end

  def segments(actor, org) do
    Access.run_in_block(actor, org, :crm, :crm, fn _ ->
      {:ok, Repo.all(from(s in Segment, where: s.organization_id == ^org, order_by: s.name))}
    end)
  end

  @doc "Segments whose purchase criteria the account is allowed to see."
  def available_segments(actor, org) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      {:ok, Ritmica.CRM.Segments.visible_segments(member, org)}
    end)
  end

  @doc "Visible segments and accessible customer counts for calculated memberships."
  def segment_directory(actor, org) do
    mode = if RelationRead.enabled?(:c), do: :consistent, else: :legacy

    with {:ok, dir} = result <- Ritmica.CRM.Segments.segment_directory(actor, org, mode) do
      if mode == :consistent do
        items = Ritmica.CRM.Relations.summaries(dir.segments, dir.counts)
        q = %{key: {:crm, :company_segments}, scope: :company}
        with :ok <- RelationRead.pages(RelationDirectory, q, {:company, org}, items), do: result
      else
        result
      end
    end
  end

  @doc "Evaluate the current segment conditions without changing membership or scheduling work."
  def preview_segment(actor, org, {:saved, segment_id})
      when segment_id in 1..9_223_372_036_854_775_807 do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, saved} <-
             Access.found(read_segment(org, segment_id)) do
        evaluate_segment(member, saved.criteria)
      end
    end)
  end

  def preview_segment(actor, org, criteria) when is_map(criteria) and map_size(criteria) > 0 do
    Access.run_in_block(actor, org, :crm, :crm, &evaluate_segment(&1, criteria))
  end

  def preview_segment(actor, org, {:page, criteria, cursor, sort, name})
      when is_map(criteria) and map_size(criteria) > 0 and
             cursor in 0..9_223_372_036_854_775_807 and sort in [:id, :newest, :name] do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, query} <- audience(member, criteria) do
        segment_page(member, query, criteria, Ritmica.ListPage.size(), cursor, sort, name)
      end
    end)
  end

  def preview_segment(_, _, _), do: {:error, :invalid_criteria}

  defp evaluate_segment(member, criteria) do
    with {:ok, query} <- audience(member, criteria) do
      total = Repo.aggregate(query, :count)
      page = Customers.customer_page(query, member, 5, 0, :name)

      {:ok,
       %{
         total: total,
         examples:
           Lifecycle.decorate(
             member,
             Enum.map(page.rows, &Map.take(&1, [:id, :branch_id, :name]))
           ),
         checked_at: DateTime.utc_now()
       }}
    end
  end

  def segment_members(actor, org, segment_id) when segment_id in 1..9_223_372_036_854_775_807 do
    with_segment(actor, org, segment_id, fn member, segment, query ->
      rows =
        Lifecycle.decorate(
          member,
          Enum.map(Repo.all(query), &Customers.visible_customer(&1, member))
        )

      if segment.enabled and RelationRead.enabled?(:c) do
        page = %{rows: rows, total: length(rows), matched: length(rows)}
        with :ok <- check_members(segment, page, :id, nil), do: {:ok, rows}
      else
        {:ok, rows}
      end
    end)
  end

  def segment_members(_, _, _), do: {:error, :invalid_filters}

  def segment_members(actor, org, segment_id, limit, after_id, sort \\ :id, name \\ nil)

  def segment_members(actor, org, segment_id, limit, after_id, sort, name)
      when sort in [:id, :newest, :name] and segment_id in 1..9_223_372_036_854_775_807 and
             is_integer(limit) and
             limit in 1..100 and
             is_integer(after_id) and after_id in 0..9_223_372_036_854_775_807 do
    with_segment(actor, org, segment_id, fn member, segment, query ->
      with {:ok, page} = result <-
             segment_page(member, query, segment.criteria, limit, after_id, sort, name) do
        if segment.enabled and RelationRead.enabled?(:c) do
          with :ok <- check_members(segment, page, sort, name), do: result
        else
          result
        end
      end
    end)
  end

  def segment_members(_, _, _, _, _, _, _), do: {:error, :invalid_filters}

  defp check_members(segment, page, sort, filter) do
    key =
      case sort do
        :id -> :segment_customers
        :name -> :segment_customers_by_name
        :newest -> :segment_customers_newest
      end

    name =
      case filter do
        {text, _} -> text
        text -> text
      end

    source = {:segment, segment.id}
    q = %{key: {:crm, key}, scope: :company, filters: %{name: name || ""}}
    items = for c <- page.rows, do: %{target: {:customer, c.id}, fields: %{name: c.name}}

    with {:ok, origin} <- Ritmica.CRM.Relations.origin(segment),
         :ok <- RelationRead.pages(RelationDirectory, q, source, items, origin),
         :ok <- RelationRead.count(RelationDirectory, q, source, page.matched, origin) do
      if page.total == page.matched and name in [nil, ""] and not is_tuple(filter) do
        :ok
      else
        RelationRead.count(RelationDirectory, %{q | filters: %{}}, source, page.total, origin)
      end
    end
  end

  defp segment_page(member, query, criteria, limit, cursor, sort, {name, status}) do
    with {:ok, matches} <- audience(member, %{"lifecycle" => status}) do
      selected = where(query, [c], c.id in subquery(select(matches, [m], m.id)))

      with {:ok, page} <- segment_page(member, selected, criteria, limit, cursor, sort, name) do
        {:ok, %{page | total: Repo.aggregate(query, :count)}}
      end
    end
  end

  defp segment_page(member, query, criteria, limit, cursor, sort, name) do
    cond do
      name in [nil, ""] ->
        total = Repo.aggregate(query, :count)
        page = Customers.customer_page(query, member, limit, cursor, sort)

        {:ok,
         Map.merge(Lifecycle.page(page, member), %{
           filters: criteria,
           total: total,
           matched: total
         })}

      valid_text?(name, 160) ->
        counts =
          from(c in exclude(query, :order_by),
            select: %{
              total: count(c.id),
              matched: filter(count(c.id), Ritmica.Search.contains_ci(c.name, ^name))
            }
          )
          |> Repo.one()

        filtered = Ritmica.CRM.Audience.matching_name(query, name)
        page = Customers.customer_page(filtered, member, limit, cursor, sort)
        {:ok, Map.merge(Lifecycle.page(page, member), Map.put(counts, :filters, criteria))}

      true ->
        {:error, :invalid_filters}
    end
  end

  defp read_segment(org, id) do
    query = if RelationRead.enabled?(:c), do: from(s in Segment, lock: "FOR SHARE"), else: Segment
    Repo.get_by(query, organization_id: org, id: id)
  end

  defp with_segment(actor, org, segment_id, fun) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, segment} <-
             Access.found(read_segment(org, segment_id)),
           {:ok, query} <- audience(member, segment.criteria) do
        fun.(member, segment, Ritmica.CRM.Segments.members(member, segment, query))
      end
    end)
  end

  defdelegate audience(member, criteria), to: Ritmica.CRM.Audience

  def discounts(actor, org, criteria, sort, page)
      when sort in [nil, "", "name", "customer", "priority"] do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with {:ok, people} <- audience(member, criteria) do
        query =
          from(d in Discount,
            join: c in subquery(exclude(people, :order_by)),
            on: c.id == d.customer_id,
            where: d.organization_id == ^org,
            select: {d, map(c, [:id, :name, :branch_id])}
          )

        ordered =
          case sort do
            "priority" -> order_by(query, [d], desc: d.priority, asc: d.id)
            "customer" -> order_by(query, [d, c], asc: fragment("lower(?)", c.name), asc: d.id)
            "name" -> order_by(query, [d], asc: fragment("lower(?)", d.name), asc: d.id)
            _ -> order_by(query, [d], [d.name, d.id])
          end

        result = Ritmica.ListPage.read(ordered, page)

        if Ritmica.RelationRead.enabled?(:m) do
          :ok =
            Ritmica.RelationRead.projected_rows(
              Ritmica.CRM.RelationDirectory,
              {:crm, :discount_rules},
              {:company, org},
              :discount,
              result.rows,
              fn {rule, _} -> rule.id end
            )
        end

        {:ok, result}
      end
    end)
  end

  def discounts(_, _, _, _, _), do: {:error, :invalid_filters}

  def set_discount(actor, org, customer, service, name, percent, priority, combinable)
      when is_integer(service) and is_integer(percent) and percent in 0..100 and
             is_integer(priority) and priority in -1000..1000 and is_boolean(combinable) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :crm,
      fn member ->
        with true <- valid_text?(name, 100),
             {:ok, customer} <- Customers.scoped_customer(member, customer),
             {:ok, _} <- Access.found(Repo.get_by(Service, organization_id: org, id: service)),
             {:ok, rule} <-
               Repo.insert(
                 %Discount{
                   organization_id: org,
                   customer_id: customer.id,
                   service_id: service,
                   name: name,
                   percent: percent,
                   revision: 1,
                   priority: priority,
                   combinable: combinable
                 },
                 conflict_target: [:organization_id, :customer_id, :service_id, :name],
                 on_conflict:
                   from(d in Discount,
                     update: [
                       set: [percent: ^percent, priority: ^priority, combinable: ^combinable],
                       inc: [revision: 1]
                     ]
                   ),
                 returning: true
               ),
             {:ok, _} <- Audit.record(actor, org, "discount.saved", rule.id) do
          {:ok, rule}
        else
          false -> {:error, :invalid_name}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  @doc false
  defdelegate price(org, customer_id, service_id, base, original_id, currency, branch \\ nil),
    to: Ritmica.Customers.Pricing

  def award(actor, org, booking_id, points, reason)
      when is_integer(points) and points in 1..1_000_000 do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with :ok <- staff_manager(member),
           true <- valid_text?(reason, 200),
           {:ok, id} <- visible_booking(member, booking_id),
           %{status: :completed} = booking <-
             Repo.one(
               from([b] in VisitFacts.scoped_bookings(member),
                 where: b.id == ^id,
                 lock: fragment("FOR NO KEY UPDATE OF ?", b),
                 select: %{id: b.id, customer_id: b.customer_id, status: b.status}
               )
             ) do
        entry = %BonusEntry{
          organization_id: org,
          booking_id: booking.id,
          customer_id: booking.customer_id,
          actor_id: actor,
          points: points,
          reason: reason
        }

        case Repo.get_by(BonusEntry, organization_id: org, booking_id: booking.id) do
          nil -> Repo.insert(entry)
          %BonusEntry{points: ^points, reason: ^reason} = previous -> {:ok, previous}
          _ -> {:error, :idempotency_conflict}
        end
      else
        false -> {:error, :invalid_reason}
        nil -> {:error, :not_found}
        %{status: _} -> {:error, :visit_not_completed}
        error -> error
      end
    end)
  end

  def bonus_balances(actor, org, branch, name, cursor, sort \\ :id)

  def bonus_balances(actor, org, branch, name, cursor, sort)
      when sort in [:id, :newest, :name] and cursor in 0..9_223_372_036_854_775_807 and
             branch in 1..9_223_372_036_854_775_807 do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      criteria = if name in [nil, ""], do: %{}, else: %{"name" => name}

      with {:ok, _} <- Access.branch(member, branch),
           {:ok, query} <- audience(member, Map.put(criteria, "branch_id", branch)) do
        page =
          Customers.customer_page(query, member, Ritmica.ListPage.size(), cursor, sort)
          |> Lifecycle.page(member)

        ids = Enum.map(page.rows, & &1.id)

        balances =
          Repo.all(
            from(e in BonusEntry,
              where: e.organization_id == ^org and e.customer_id in ^ids,
              group_by: e.customer_id,
              select: {e.customer_id, sum(e.points)}
            )
          )
          |> Map.new()

        {:ok, %{rows: page.rows, balances: balances, next: page.next}}
      end
    end)
  end

  def bonus_balances(_, _, _, _, _, _), do: {:error, :invalid_filters}

  def bonus_balance(actor, org, customer_id) do
    with_bonus(actor, org, customer_id, fn query, _member ->
      entries = Repo.all(order_by(query, [e], e.id))
      bonus_links(:customer_bonuses, {:customer, customer_id}, entries)
      %{entries: entries, balance: Enum.sum_by(entries, & &1.points)}
    end)
  end

  def bonus_page(actor, org, customer, page) do
    with_bonus(actor, org, customer, fn query, member ->
      result = Ritmica.ListPage.read(order_by(query, [e], desc: e.id), page)

      bonus_links(:customer_bonuses, {:customer, customer}, result.rows)

      Map.merge(result, %{
        balance: Repo.aggregate(query, :sum, :points) || 0,
        authors: Ritmica.HistoryAuthors.names(member, result.rows),
        booking_branches: visible_booking_branches(member, result.rows)
      })
    end)
  end

  def visit_bonus(actor, org, customer, visit) do
    with_bonus(actor, org, customer, fn query, _member ->
      Repo.one(where(query, [e], e.booking_id == ^visit))
      |> tap(&bonus_links(:visit_bonus, {:booking, visit}, List.wrap(&1)))
    end)
  end

  defp bonus_links(key, source, entries) do
    if Ritmica.RelationRead.enabled?(:m) do
      :ok =
        Ritmica.RelationRead.references(
          Ritmica.CRM.RelationDirectory,
          {:crm, key},
          source,
          :bonus_entry,
          entries
        )
    end
  end

  defp with_bonus(actor, org, id, fun) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, customer} <- Customers.scoped_customer(member, id) do
        {:ok,
         fun.(
           from(e in BonusEntry,
             where: e.organization_id == ^org and e.customer_id == ^customer.id
           ),
           member
         )}
      end
    end)
  end

  defp category_exists(_, nil), do: :ok

  defp category_exists(org, id) do
    if Repo.get_by(Category, organization_id: org, id: id), do: :ok, else: {:error, :not_found}
  end

  @doc false
  defdelegate valid_text?(value, max), to: Ritmica.TextValidation
  @doc false
  defdelegate staff_manager(member), to: Ritmica.Permissions

  defdelegate create_segment(actor, org, name, description, criteria, activate),
    to: Ritmica.CRM.Segments,
    as: :create

  defdelegate update_segment(actor, org, id, action), to: Ritmica.CRM.Segments, as: :update
  defdelegate funnel(actor, org, branch, params), to: Ritmica.CRM.Funnel, as: :load

  defp visible_booking(member, id) when is_integer(id),
    do:
      Access.found(
        Repo.one(from(b in VisitFacts.scoped_bookings(member), where: b.id == ^id, select: b.id))
      )

  defp visible_booking(_, _), do: {:error, :not_found}

  defp visible_booking_branches(member, entries) do
    ids = for %{booking_id: id} <- entries, is_integer(id), do: id

    Repo.all(
      from(b in VisitFacts.scoped_bookings(member),
        where: b.id in ^ids,
        select: {b.id, b.branch_id}
      )
    )
    |> Map.new()
  end
end
