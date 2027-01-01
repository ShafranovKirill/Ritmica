defmodule Ritmica.Payroll do
  @moduledoc "Versioned staff remuneration records in minor currency units."
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{Access, Audit, TextValidation, ReportMetrics, Repo}
  alias Ritmica.Payroll.Performer
  alias Ritmica.Payroll.Rule

  @rule_version 1
  @max_minor 999_999_999_999

  schema "payroll_statements" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:actor_id, :id)
    field(:starts_on, :date)
    field(:ends_on, :date)
    field(:revision, :integer)
    field(:rule_version, :integer)
    field(:base_minor, :integer)
    field(:total_minor, :integer)
    field(:currency, :string)
    field(:adjustments, :map)
    field(:current_activity, :map, virtual: true)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def record(
        actor,
        org,
        branch_id,
        performer_id,
        %Date{} = start,
        %Date{} = stop,
        base,
        currency,
        adjustments,
        rule_id \\ nil
      ) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :reports_and_payroll,
      fn member ->
        with {:ok, _} <- ReportMetrics.validate_period(start, stop),
             {:ok, branch} <- Access.branch(member, branch_id),
             {:ok, performer} <- performer(org, branch.id, performer_id),
             {:ok, rule} <- applicable_rule(org, rule_id, start, stop),
             {:ok, items, total} <- preview(base, currency, adjustments),
             {:ok, statement} <-
               persist(
                 actor,
                 org,
                 branch.id,
                 performer.id,
                 start,
                 stop,
                 base,
                 currency,
                 include_rule(items, rule),
                 total
               ) do
          {:ok,
           %{
             statement
             | current_activity:
                 current_activity(member, branch, performer.id, start, stop, currency)
           }}
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  # Activity is informational. The agreed base and revision fingerprint stay manual.
  defp current_activity(member, branch, performer, start, stop, currency) do
    if member.role in [:owner, :admin] and Ritmica.Permissions.available?(member, :finance) and
         Ritmica.Blocks.enabled?(member.organization_id, :payments) do
      ids = Ritmica.VisitFacts.completed_ids(member, branch, performer, start, stop, currency)
      %{completed: length(ids), paid_minor: Ritmica.Payments.VisitBalances.paid_minor(ids)}
    end
  end

  def registry(member, branches) do
    from(s in __MODULE__,
      where: s.organization_id == ^member.organization_id and s.branch_id in subquery(branches),
      select:
        map(s, [
          :id,
          :branch_id,
          :performer_id,
          :starts_on,
          :ends_on,
          :revision,
          :currency,
          :total_minor,
          :inserted_at
        ])
    )
  end

  def rules(actor, org) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn _ ->
      {:ok, Repo.all(from(r in Rule, where: r.organization_id == ^org, order_by: r.id))}
    end)
  end

  def rule_page(actor, org, params) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn _ ->
      query = from(r in Rule, where: r.organization_id == ^org)

      ordered =
        case params["sort"] do
          "name" -> order_by(query, [r], [fragment("lower(?)", r.name), r.id])
          "date" -> order_by(query, [r], [r.starts_on, r.id])
          _ -> order_by(query, [r], r.id)
        end

      {:ok, Ritmica.ListPage.read(ordered, params["page"])}
    end)
  end

  def create_rule(actor, org, attrs) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :reports_and_payroll,
      fn _ ->
        insert_rule(org, attrs)
      end,
      "FOR NO KEY UPDATE"
    )
  end

  defp insert_rule(org, attrs) do
    changeset = Rule.changeset(org, attrs)

    case Ecto.Changeset.apply_action(changeset, :insert) do
      {:ok, rule} ->
        filters = [organization_id: org, name: rule.name, starts_on: rule.starts_on]

        case Repo.get_by(Rule, filters) do
          %{ends_on: finish, description: desc} = previous
          when finish == rule.ends_on and desc == rule.description ->
            {:ok, previous}

          _ ->
            Repo.insert(changeset)
        end

      error ->
        error
    end
  end

  def preview(base, currency, adjustments) do
    cond do
      not (is_integer(base) and base in 0..@max_minor) -> {:error, :invalid_base}
      not valid_currency?(currency) -> {:error, :invalid_currency}
      true -> calculate(base, adjustments)
    end
  end

  def rule_applies?(rule, start, stop) do
    Date.compare(rule.starts_on, start) != :gt and
      (is_nil(rule.ends_on) or Date.compare(rule.ends_on, stop) != :lt)
  end

  defp performer(org, branch, id) when is_integer(id) do
    Access.found(
      Repo.one(
        from(p in Performer,
          join: b in "performer_branches",
          on: b.performer_id == p.id and b.organization_id == p.organization_id,
          where: p.id == ^id and p.organization_id == ^org and b.branch_id == ^branch
        )
      )
    )
  end

  defp performer(_, _, _), do: {:error, :not_found}

  defp applicable_rule(_, nil, _, _), do: {:ok, nil}

  defp applicable_rule(org, id, start, stop) do
    case Repo.get_by(Rule, id: id, organization_id: org) do
      nil -> {:error, :invalid_rule}
      rule -> if rule_applies?(rule, start, stop), do: {:ok, rule}, else: {:error, :invalid_rule}
    end
  end

  defp include_rule(items, nil), do: items

  defp include_rule(items, rule),
    do: Map.put(items, "rule", %{"id" => rule.id, "name" => rule.name, "basis" => "manual"})

  def history(actor, org, branch_id, start, stop),
    do: history(actor, org, branch_id, start, stop, nil)

  def history(actor, org, branch_id, %Date{} = start, %Date{} = stop, options) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn member ->
      with {:ok, _} <- ReportMetrics.validate_period(start, stop),
           {:ok, branch} <- Access.branch(member, branch_id) do
        query =
          from(s in __MODULE__,
            where:
              s.organization_id == ^org and s.branch_id == ^branch.id and
                s.starts_on == ^start and s.ends_on == ^stop
          )

        case options do
          nil ->
            {:ok,
             statements(
               Repo.all(order_by(query, [s], [s.performer_id, desc: s.revision, asc: s.id])),
               branch.id
             )}

          {params, revision} ->
            {:ok, statement_page(query, params, revision, branch.id)}
        end
      end
    end)
  end

  defp statements(rows, branch) do
    if Ritmica.RelationRead.enabled?(:m) do
      groups = Enum.group_by(rows, & &1.performer_id, & &1.id)

      Ritmica.Money.Relations.dependencies(
        :performer_statements,
        Enum.map(Map.keys(groups), &{:performer, &1}),
        :statement,
        &Enum.sort(Map.fetch!(groups, &1))
      )
    end

    Ritmica.Money.Relations.rows(rows, :payroll_statements, {:location, branch}, :statement)
  end

  defp statement_page(query, params, revision, branch) do
    query =
      from(s in query,
        left_join: p in Performer,
        on: p.organization_id == s.organization_id and p.id == s.performer_id,
        select: {s, p.name}
      )

    sorted =
      case params["sort"] do
        "name" -> order_by(query, [_, p], asc_nulls_last: p.name)
        "amount" -> order_by(query, [s], desc: s.total_minor)
        _ -> query
      end

    page =
      sorted
      |> order_by([s], [s.performer_id, desc: s.revision, asc: s.id])
      |> Ritmica.ListPage.read(params["page"])

    selected =
      if revision,
        do: Enum.find(page.rows, fn {s, _} -> s.id == revision end) || Repo.get(query, revision)

    statements(for({s, _} <- [selected | page.rows], do: s) |> Enum.uniq_by(& &1.id), branch)

    names =
      for {s, name} when is_binary(name) <- [selected | page.rows],
          into: %{},
          do: {s.performer_id, name}

    %{
      page: page,
      statements: Enum.map(page.rows, &elem(&1, 0)),
      revision: selected && elem(selected, 0),
      names: names
    }
  end

  defp calculate(base, adjustments) when is_list(adjustments) and length(adjustments) <= 100 do
    result =
      Enum.reduce_while(adjustments, {:ok, base, []}, fn
        %{kind: kind, amount_minor: amount, reason: reason}, {:ok, acc, rows}
        when kind in [:bonus, :penalty] and is_integer(amount) and amount in 1..@max_minor ->
          if TextValidation.valid_text?(reason, 200) do
            row = %{"kind" => Atom.to_string(kind), "amount_minor" => amount, "reason" => reason}
            delta = if kind == :bonus, do: amount, else: -amount
            {:cont, {:ok, acc + delta, [row | rows]}}
          else
            {:halt, {:error, :adjustment_reason_required}}
          end

        _, _ ->
          {:halt, {:error, :invalid_adjustments}}
      end)

    case result do
      {:ok, total, rows} -> {:ok, %{"items" => Enum.reverse(rows)}, total}
      error -> error
    end
  end

  defp calculate(_, _), do: {:error, :invalid_adjustments}

  defp persist(actor, org, branch, performer, start, stop, base, currency, items, total) do
    query =
      from(s in __MODULE__,
        where:
          s.organization_id == ^org and s.branch_id == ^branch and
            s.performer_id == ^performer and s.starts_on == ^start and s.ends_on == ^stop,
        order_by: [desc: s.revision],
        limit: 1
      )

    case Repo.one(query) do
      %{base_minor: ^base, currency: ^currency, adjustments: ^items, rule_version: @rule_version} =
          previous ->
        {:ok, previous}

      previous ->
        revision = if previous, do: previous.revision + 1, else: 1

        with {:ok, statement} <-
               Repo.insert(%__MODULE__{
                 organization_id: org,
                 branch_id: branch,
                 performer_id: performer,
                 actor_id: actor,
                 starts_on: start,
                 ends_on: stop,
                 revision: revision,
                 rule_version: @rule_version,
                 base_minor: base,
                 total_minor: total,
                 currency: currency,
                 adjustments: items
               }),
             {:ok, _} <- Audit.record(actor, org, "payroll.recorded", statement.id) do
          {:ok, statement}
        end
    end
  end

  defp valid_currency?(currency),
    do:
      is_binary(currency) and byte_size(currency) == 3 and Regex.match?(~r/^[A-Z]{3}$/, currency)
end
