defmodule Ritmica.CRM do
  @moduledoc "Customer classification, saved audiences, and booking-linked loyalty."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Customers, Repo}
  alias Ritmica.Catalog.Service
  alias Ritmica.CRM.{BonusEntry, Category, Discount, Segment}
  alias Ritmica.Scheduling.{Booking, Journal}

  @stages ~w(new contacted booked retained lost)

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

  def save_category(actor, org, name) when is_binary(name) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      if valid_text?(name, 100) do
        Repo.insert(%Category{organization_id: org, name: name},
          conflict_target: [:organization_id, :name],
          on_conflict: [set: [name: name]],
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
        |> change(name: String.trim(name), description: String.trim(description))
        |> validate_required([:name])
        |> validate_length(:name, max: 100)
        |> validate_length(:description, max: 1000)
        |> unique_constraint(:name, name: :customer_categories_organization_id_name_index)
        |> Repo.insert_or_update()
      end
    end)
  end

  defp category_for_write(org, nil), do: {:ok, %Category{organization_id: org}}

  defp category_for_write(org, id) when is_integer(id) do
    from(c in Category, where: c.organization_id == ^org and c.id == ^id, lock: "FOR UPDATE")
    |> Repo.one()
    |> Access.found()
  end

  def delete_category(actor, org, id) when is_integer(id) do
    Access.run_in_block(actor, org, :manage, :crm, fn _ ->
      with {:ok, category} <- category_for_write(org, id) do
        from(c in Customers.Customer, where: c.organization_id == ^org and c.category_id == ^id)
        |> Repo.update_all(set: [category_id: nil])

        Repo.delete(category)
      end
    end)
  end

  def category_members(actor, org, id, page, search) when is_integer(id) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      filters = if search, do: %{"name" => search}, else: %{"category_id" => id}

      with {:ok, category} <- Access.found(Repo.get_by(Category, organization_id: org, id: id)),
           {:ok, query} <- audience(member, filters) do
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

        {:ok, %{category: category, members: Ritmica.ListPage.read(rows, page)}}
      end
    end)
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

  def classify(actor, org, customer_id, category_id, stage)
      when (is_integer(category_id) or is_nil(category_id)) and stage in @stages do
    classify_fields(actor, org, customer_id, %{category_id: category_id, stage: stage})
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

  def move_stage(actor, org, customer_id, stage) when stage in @stages do
    classify_fields(actor, org, customer_id, %{stage: stage})
  end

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
        {:ok, Enum.map(Repo.all(query), &Customers.visible_customer(&1, member))}
      end
    end)
  end

  def search_page(actor, org, criteria, cursor, sort)
      when sort in [:id, :newest, :name] and is_integer(cursor) and cursor >= 0 do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, query} <- audience(member, criteria) do
        {:ok, Customers.customer_page(query, member, Ritmica.ListPage.size(), cursor, sort)}
      end
    end)
  end

  def save_segment(actor, org, name, criteria) do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with true <- valid_text?(name, 100),
           {:ok, _} <- audience(member, criteria) do
        Repo.insert(%Segment{organization_id: org, name: name, criteria: criteria},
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

  def segment_members(actor, org, segment_id) when is_integer(segment_id) do
    with_segment(actor, org, segment_id, fn member, _, query ->
      {:ok, Enum.map(Repo.all(query), &Customers.visible_customer(&1, member))}
    end)
  end

  def segment_members(actor, org, segment_id, limit, after_id, sort \\ :id, name \\ nil)

  def segment_members(actor, org, segment_id, limit, after_id, sort, name)
      when sort in [:id, :newest, :name] and is_integer(segment_id) and is_integer(limit) and
             limit in 1..100 and
             is_integer(after_id) and after_id in 0..9_223_372_036_854_775_807 do
    with_segment(actor, org, segment_id, fn member, segment, query ->
      if name in [nil, ""] or valid_text?(name, 160) do
        total = Repo.aggregate(query, :count)
        filtered = if name in [nil, ""], do: query, else: matching_name(query, name)
        page = Customers.customer_page(filtered, member, limit, after_id, sort)
        {:ok, Map.merge(page, %{filters: segment.criteria, total: total})}
      else
        {:error, :invalid_filters}
      end
    end)
  end

  def segment_members(_, _, _, _, _, _, _), do: {:error, :invalid_filters}

  defp with_segment(actor, org, segment_id, fun) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, segment} <-
             Access.found(Repo.get_by(Segment, organization_id: org, id: segment_id)),
           {:ok, query} <- audience(member, segment.criteria) do
        fun.(member, segment, Ritmica.CRM.Segments.members(member, segment, query))
      end
    end)
  end

  defp matching_name(q, name) do
    text =
      name
      |> String.replace("\\", "\\\\")
      |> String.replace("%", "\\%")
      |> String.replace("_", "\\_")

    from(c in q, where: ilike(c.name, ^("%" <> text <> "%")))
  end

  @doc false
  def audience(member, criteria) when is_map(criteria) do
    query = from(c in Customers.scoped_customers(member), as: :audience, order_by: c.id)

    Enum.reduce_while(criteria, {:ok, query}, fn
      {"name", name}, {:ok, q} ->
        if valid_text?(name, 160) do
          {:cont, {:ok, matching_name(q, name)}}
        else
          {:halt, {:error, :invalid_criteria}}
        end

      {"tag", tag}, {:ok, q} when is_binary(tag) ->
        {:cont, {:ok, from(c in q, where: ^tag in c.tags)}}

      {"stage", stage}, {:ok, q} when stage in @stages ->
        {:cont, {:ok, from(c in q, where: c.stage == ^stage)}}

      {"category_id", id}, {:ok, q}
      when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 ->
        {:cont, {:ok, from(c in q, where: c.category_id == ^id)}}

      {"branch_id", id}, {:ok, q}
      when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 ->
        {:cont, {:ok, from(c in q, where: c.branch_id == ^id)}}

      {key, value}, {:ok, q}
      when key in ~w(last_visit_from last_visit_until turnover pass_status marketing_consent visit_state inactive_days) ->
        case Ritmica.CRM.AudienceFilters.apply(q, member, key, value) do
          {:ok, filtered} -> {:cont, {:ok, filtered}}
          error -> {:halt, error}
        end

      _, _ ->
        {:halt, {:error, :invalid_criteria}}
    end)
  end

  def audience(_, _), do: {:error, :invalid_criteria}

  def discounts(actor, org, criteria, sort, page) do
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

        {:ok, Ritmica.ListPage.read(ordered, page)}
      end
    end)
  end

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
  def price(org, customer_id, service_id, base, original_id, currency, branch \\ nil) do
    price_with_rules(
      org,
      customer_id,
      service_id,
      base,
      original_id,
      currency,
      branch,
      Ritmica.Blocks.enabled?(org, :crm)
    )
  end

  defp price_with_rules(
         org,
         customer_id,
         service_id,
         base,
         original_id,
         currency,
         branch,
         enabled?
       ) do
    original = original_id && Repo.get_by(Booking, id: original_id, organization_id: org)
    snapshot = original && original.terms["discount"]

    if snapshot && branch in [nil, original.branch_id] && original.service_id == service_id &&
         original.currency == currency && snapshot["base_minor"] == base do
      {original.price_minor, snapshot}
    else
      rules =
        if enabled? do
          Repo.all(
            from(d in Discount,
              where:
                d.organization_id == ^org and
                  d.customer_id == ^customer_id and d.service_id == ^service_id and d.percent > 0,
              order_by: [desc: d.priority, asc: d.id]
            )
          )
        else
          []
        end

      promotion = if enabled? && branch, do: Ritmica.Promotions.best(org, branch)
      personal = discounted_price(rules, base)

      if promotion &&
           (rules == [] || base - div(base * promotion.percent, 100) < elem(personal, 0)) do
        {base - div(base * promotion.percent, 100),
         %{
           base_minor: base,
           rules: [
             %{
               id: promotion.id,
               name: promotion.name,
               percent: promotion.percent,
               kind: "promotion",
               revision: Repo.revision(promotion),
               priority: 0,
               combinable: false
             }
           ]
         }}
      else
        personal
      end
    end
  end

  defp discounted_price(rules, base) do
    case rules do
      [] ->
        {base, nil}

      [first | rest] ->
        selected =
          if first.combinable, do: [first | Enum.filter(rest, & &1.combinable)], else: [first]

        price =
          Enum.reduce(selected, base, fn rule, amount ->
            amount - div(amount * rule.percent, 100)
          end)

        keys = [:id, :revision, :name, :percent, :priority, :combinable]
        {price, %{base_minor: base, rules: Enum.map(selected, &Map.take(&1, keys))}}
    end
  end

  def award(actor, org, booking_id, points, reason)
      when is_integer(points) and points in 1..1_000_000 do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with :ok <- staff_manager(member),
           true <- valid_text?(reason, 200),
           {:ok, booking} <- Journal.note_target(member, booking_id),
           %Booking{status: :completed} <-
             Repo.one(from(b in Booking, where: b.id == ^booking.id, lock: "FOR NO KEY UPDATE")) do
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
        %Booking{} -> {:error, :visit_not_completed}
        error -> error
      end
    end)
  end

  def bonus_balances(actor, org, branch, name, cursor, sort \\ :id)
      when sort in [:id, :newest, :name] do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      criteria = if name in [nil, ""], do: %{}, else: %{"name" => name}

      with {:ok, _} <- Access.branch(member, branch),
           {:ok, query} <- audience(member, Map.put(criteria, "branch_id", branch)) do
        page = Customers.customer_page(query, member, Ritmica.ListPage.size(), cursor, sort)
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

  def bonus_balance(actor, org, customer_id) do
    with_bonus(actor, org, customer_id, fn query, _member ->
      entries = Repo.all(order_by(query, [e], e.id))
      %{entries: entries, balance: Enum.sum_by(entries, & &1.points)}
    end)
  end

  def bonus_page(actor, org, customer, page) do
    with_bonus(actor, org, customer, fn query, member ->
      result = Ritmica.ListPage.read(order_by(query, [e], desc: e.id), page)

      Map.merge(result, %{
        balance: Repo.aggregate(query, :sum, :points) || 0,
        authors: Ritmica.HistoryAuthors.names(member, result.rows),
        booking_branches: Ritmica.Scheduling.Journal.benefit_booking_branches(member, result.rows)
      })
    end)
  end

  def visit_bonus(actor, org, customer, visit) do
    with_bonus(actor, org, customer, fn query, _member ->
      Repo.one(where(query, [e], e.booking_id == ^visit))
    end)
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
  def valid_text?(value, max) when is_binary(value),
    do:
      byte_size(value) in 1..(max * 4) and String.valid?(value) and
        String.trim(value) != "" and not String.contains?(value, <<0>>) and
        String.length(value) <= max

  def valid_text?(_, _), do: false

  @doc false
  def staff_manager(%{role: role}) when role in [:owner, :admin], do: :ok
  def staff_manager(_), do: {:error, :forbidden}

  defdelegate create_segment(actor, org, name, description, criteria, activate),
    to: Ritmica.CRM.Segments,
    as: :create

  defdelegate update_segment(actor, org, id, action), to: Ritmica.CRM.Segments, as: :update
  defdelegate funnel(actor, org, branch, params), to: Ritmica.CRM.Funnel, as: :load
end
