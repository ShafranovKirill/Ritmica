defmodule Ritmica.LoyaltyScope do
  @moduledoc "Branch availability for new operations only. Issued products own their terms."
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, Audit, Repo, Promotions}
  alias Ritmica.BenefitTypes.Type
  alias Ritmica.Catalog.{Service, Shared}
  alias Ritmica.Organizations.Branch

  def directory(query, b) do
    from(t in query,
      where:
        t.owner_branch_id == ^b or
          (is_nil(t.owner_branch_id) and
             (not is_nil(t.disabled_branch_ids) or t.branch_ids == [] or ^b in t.branch_ids)),
      select_merge: %{
        branch_visible: is_nil(t.disabled_branch_ids) or ^b not in t.disabled_branch_ids
      }
    )
  end

  def available(query, b) do
    from(t in query,
      where:
        (t.owner_branch_id == ^b and
           (is_nil(t.disabled_branch_ids) or ^b not in t.disabled_branch_ids)) or
          (is_nil(t.owner_branch_id) and
             ((is_nil(t.disabled_branch_ids) and (t.branch_ids == [] or ^b in t.branch_ids)) or
                ^b not in t.disabled_branch_ids))
    )
  end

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

  def prepare(actor, org, b, changes, attrs, targets) do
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
             if(shared or was_shared, do: permission, else: local(old))
           ),
         :ok <- dependencies(apply_changes(changes), shared, b),
         :ok <- Shared.confirm(old, org, b, was_shared, shared, attrs),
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

  def record(actor, org, branch, old, saved) do
    operation =
      cond do
        old.owner_branch_id == saved.owner_branch_id -> ".saved"
        is_nil(saved.owner_branch_id) -> ".shared"
        true -> ".localized"
      end

    Audit.record(actor, org, subject(saved) <> operation, saved.id, branch, subject(saved))
  end

  defp subject(%Type{}), do: "benefit_type"
  defp subject(%Promotions{}), do: "promotion"
  defp local(%Type{}), do: :finance
  defp local(%Promotions{}), do: :crm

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
      Enum.sort(Repo.all(eligible)) != Enum.sort(ids) ->
        {:error, :service_scope}

      !shared && t.id &&
          Repo.exists?(
            from(l in "service_pass_types",
              join: s in Service,
              on: s.id == l.service_id,
              where:
                l.benefit_type_id == ^t.id and
                    (is_nil(s.owner_branch_id) or s.owner_branch_id != ^b)
            )
          ) ->
        {:error, :dependent_services}

      true ->
        :ok
    end
  end

  defp dependencies(_, _, _), do: :ok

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
    change(item, disabled_branch_ids: exclusions(item.disabled_branch_ids || [], branch, visible))
  end

  defp exclusions(ids, branch, visible) do
    remaining = List.delete(ids, branch)
    if visible, do: remaining, else: [branch | remaining]
  end
end
