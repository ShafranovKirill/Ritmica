defmodule Ritmica.LoyaltyScope do
  @moduledoc "Branch availability for new operations only. Issued products own their terms."
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, Audit, Repo, Promotions}
  alias Ritmica.BenefitTypes.Type

  defdelegate directory(query, b), to: Ritmica.Catalog.ProductScope
  defdelegate available(query, b), to: Ritmica.Catalog.ProductScope

  def check_pass(org, branch, %{benefit_type_id: id}) when is_integer(id) do
    case Repo.one(
           from(t in available(Type, branch),
             where: t.id == ^id and t.organization_id == ^org and t.kind == :pass,
             lock: "FOR SHARE"
           )
         ) do
      nil -> {:error, :not_found}
      _ -> :ok
    end
  end

  def check_pass(_, _, _), do: :ok

  defp subject(%Type{}), do: "benefit_type"
  defp subject(%Promotions{}), do: "promotion"
  defp local(%Type{}), do: :finance
  defp local(%Promotions{}), do: :crm

  def benefit_visibility(actor, org, b, %Type{id: id}, visible),
    do: visibility(actor, org, b, Type, id, visible)

  def benefit_visibility(_, _, _, _, _), do: {:error, :invalid_input}

  def promotion_visibility(actor, org, b, %Promotions{id: id}, visible),
    do: visibility(actor, org, b, Promotions, id, visible)

  def promotion_visibility(_, _, _, _, _), do: {:error, :invalid_input}

  def visibility(actor, org, b, schema, id, visible)
      when schema in [Type, Promotions] and is_boolean(visible) and is_integer(id) do
    block = if schema == Type, do: :passes_and_gift_cards, else: :crm

    Access.run_in_block(
      actor,
      org,
      :edit_branch,
      block,
      fn m ->
        with {:ok, _} <- Access.branch(m, b),
             {:ok, _} <- Access.authorize(actor, org, local(struct(schema))),
             {:ok, t} <-
               Access.found(
                 Repo.one(
                   from(t in schema,
                     where:
                       t.id == ^id and t.organization_id == ^org and
                         ((is_nil(t.owner_branch_id) and not is_nil(t.disabled_branch_ids)) or
                            t.owner_branch_id == ^b),
                     lock: "FOR UPDATE"
                   )
                 )
               ) do
          action = subject(t)

          with {:ok, row} <- Repo.update(visibility_change(t, b, visible)),
               {:ok, _} <-
                 Audit.record(
                   actor,
                   org,
                   action <> if(visible, do: ".enabled", else: ".disabled"),
                   id,
                   b,
                   action
                 ),
               do: {:ok, row}
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def visibility(_, _, _, _, _, _), do: {:error, :invalid_input}

  # Local promotions already have an active flag in the editor.
  defp visibility_change(%Promotions{owner_branch_id: branch} = item, branch, visible),
    do: change(item, active: visible)

  defp visibility_change(item, branch, visible) do
    change(item,
      disabled_branch_ids:
        Ritmica.Payments.ProductChanges.exclusions(
          item.disabled_branch_ids || [],
          branch,
          visible
        )
    )
  end
end
