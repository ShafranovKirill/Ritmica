defmodule Ritmica.Payroll do
  @moduledoc "Versioned staff remuneration records in minor currency units."
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{Access, Audit, CRM, Reports, Repo}
  alias Ritmica.Catalog.Performer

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
        adjustments
      )
      when is_integer(performer_id) and is_integer(base) and base in 0..@max_minor do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :reports_and_payroll,
      fn member ->
        with {:ok, _} <- Reports.validate_period(start, stop),
             {:ok, branch} <- Access.branch(member, branch_id),
             true <- valid_currency?(currency),
             {:ok, performer} <-
               Access.found(
                 Repo.one(
                   from(p in Performer,
                     join: b in "performer_branches",
                     on: b.performer_id == p.id and b.organization_id == p.organization_id,
                     where:
                       p.id == ^performer_id and p.organization_id == ^org and
                         b.branch_id == ^branch.id
                   )
                 )
               ),
             {:ok, items, total} <- calculate(base, adjustments),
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
                 items,
                 total
               ) do
          {:ok, statement}
        else
          false -> {:error, :invalid_currency}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def history(actor, org, branch_id, %Date{} = start, %Date{} = stop) do
    Access.run_in_block(actor, org, :manage, :reports_and_payroll, fn member ->
      with {:ok, _} <- Reports.validate_period(start, stop),
           {:ok, branch} <- Access.branch(member, branch_id) do
        {:ok,
         Repo.all(
           from(s in __MODULE__,
             where:
               s.organization_id == ^org and s.branch_id == ^branch.id and
                 s.starts_on == ^start and s.ends_on == ^stop,
             order_by: [s.performer_id, desc: s.revision]
           )
         )}
      end
    end)
  end

  defp calculate(base, adjustments) when is_list(adjustments) and length(adjustments) <= 100 do
    result =
      Enum.reduce_while(adjustments, {:ok, base, []}, fn
        %{kind: kind, amount_minor: amount, reason: reason}, {:ok, acc, rows}
        when kind in [:bonus, :penalty] and is_integer(amount) and amount in 1..@max_minor ->
          if CRM.valid_text?(reason, 200) do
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
