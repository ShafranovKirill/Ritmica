defmodule Ritmica.Payments.ProductChanges do
  @moduledoc "Authorize, validate and audit a change of sales scope."
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, Audit, Repo}
  alias Ritmica.BenefitTypes.Type
  alias Ritmica.Payments.ProductChanges.{Service, Branch}

  def prepare(kind, actor, org, b, changes, attrs, targets) do
    old = changes.data
    was_shared = is_nil(old.owner_branch_id)

    shared =
      is_nil(b) or
        Map.get(attrs, :shared, Map.get(attrs, "shared", was_shared)) in [true, "true", "on"]

    permission = if match?(%Type{}, old), do: :shared_benefits, else: :shared_promotions

    with {:ok, _} <-
           Access.authorize(
             actor,
             org,
             if(shared or was_shared, do: permission, else: local(kind))
           ),
         :ok <- dependencies(apply_changes(changes), shared, b),
         :ok <- Ritmica.Catalog.SharingReview.confirm(old, org, b, was_shared, shared, attrs),
         {:ok, scoped} <- scope_changes(changes, old, was_shared, shared, targets, org, b) do
      enabled = Map.get(attrs, :branch_enabled, attrs["branch_enabled"])

      if b && enabled in ["true", "false"] && (shared || match?(%Type{}, old)) do
        ids = get_field(scoped, :disabled_branch_ids) || []
        {:ok, put_change(scoped, :disabled_branch_ids, exclusions(ids, b, enabled == "true"))}
      else
        {:ok, scoped}
      end
    end
  end

  defp scope_changes(changes, old, was_shared, shared, targets, org, b) do
    cond do
      old.id && !was_shared && !shared ->
        {:ok, changes}

      old.id && was_shared && is_nil(old.disabled_branch_ids) ->
        {:error, :invalid_selection}

      old.id && shared && was_shared ->
        {:ok, changes}

      shared ->
        disabled =
          if targets == [],
            do: [],
            else:
              Repo.all(
                from(x in Branch,
                  where: x.organization_id == ^org and x.id not in ^targets,
                  select: x.id
                )
              )

        {:ok,
         change(changes,
           owner_branch_id: nil,
           branch_ids: targets,
           disabled_branch_ids: disabled
         )}

      true ->
        {:ok, change(changes, owner_branch_id: b, branch_ids: [b], disabled_branch_ids: nil)}
    end
  end

  def record(kind, actor, org, branch, old, saved) do
    operation =
      cond do
        old.owner_branch_id == saved.owner_branch_id -> ".saved"
        is_nil(saved.owner_branch_id) -> ".shared"
        true -> ".localized"
      end

    Audit.record(actor, org, subject(kind) <> operation, saved.id, branch, subject(kind))
  end

  defp subject(:benefit), do: "benefit_type"
  defp subject(:promotion), do: "promotion"
  defp local(:benefit), do: :finance
  defp local(:promotion), do: :crm

  defp dependencies(%Type{} = t, shared, b) do
    ids = List.wrap(t.terms["service_id"]) ++ List.wrap(t.terms["service_ids"])

    services =
      from(s in Service,
        where: s.organization_id == ^t.organization_id and s.id in ^ids,
        select: s.id,
        lock: "FOR SHARE"
      )

    eligible =
      if shared,
        do: from(s in services, where: is_nil(s.owner_branch_id) and s.unified),
        else:
          from(s in services,
            join: a in "service_branches",
            on: a.service_id == s.id and a.branch_id == ^b,
            where:
              a.active == true and a.visible == true and
                (is_nil(s.owner_branch_id) or s.owner_branch_id == ^b)
          )

    cond do
      Enum.sort(
        if b,
          do:
            Ritmica.Money.Relations.rows(
              Repo.all(eligible),
              :eligible_services,
              {:location, b},
              :service,
              & &1
            ),
          else: Repo.all(eligible)
      ) != Enum.sort(ids) ->
        {:error, :service_scope}

      !shared && t.id &&
          Ritmica.Money.Relations.blocked?(
            t.id,
            b,
            Repo.exists?(
              from(l in "service_pass_types",
                join: s in Service,
                on: s.id == l.service_id,
                where:
                  l.benefit_type_id == ^t.id and
                      (is_nil(s.owner_branch_id) or s.owner_branch_id != ^b)
              )
            )
          ) ->
        {:error, :dependent_services}

      true ->
        :ok
    end
  end

  defp dependencies(_, _, _), do: :ok

  def exclusions(ids, branch, visible) do
    remaining = List.delete(ids, branch)
    if visible, do: remaining, else: [branch | remaining]
  end
end
