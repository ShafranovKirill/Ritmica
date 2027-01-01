defmodule Ritmica.BenefitTypes do
  @moduledoc "Reusable, organization-scoped terms for passes and gift certificates."
  import Ecto.Query
  require Ritmica.Search
  import Ecto.Changeset

  alias Ritmica.LoyaltyScope
  alias Ritmica.{Access, Certificates, Customers, Passes, Payments, Repo}
  alias Ritmica.Command

  alias Ritmica.BenefitTypes.Type

  def list(actor, org), do: list(actor, org, nil)

  def list(actor, org, branch), do: list(actor, org, branch, :sale)

  def list(actor, org, branch, mode),
    do:
      read_types(actor, org, branch, mode, fn query ->
        Ritmica.Money.Relations.rows(
          Repo.all(query),
          if(mode == :sale, do: :sale_types, else: :managed_types),
          {:company, org},
          :benefit_type
        )
      end)

  def directory_page(actor, org, branch, kind, sort, page, edit_id, name \\ nil) do
    if kind in [nil, "", "pass", "certificate"] and
         sort in [nil, "", "reverse", "kind", "lowest", "highest"] and
         (is_nil(edit_id) or edit_id in 1..9_223_372_036_854_775_807) and
         (is_nil(branch) or branch in 1..9_223_372_036_854_775_807) and
         Ritmica.TextValidation.optional_text?(name, 120) do
      directory(actor, org, branch, kind, sort, page, edit_id, name)
    else
      {:error, :invalid_filters}
    end
  end

  defp directory(actor, org, branch, kind, sort, page, edit_id, name) do
    read_types(actor, org, branch, :manage, fn base ->
      query =
        case kind do
          "certificate" -> where(base, [t], t.kind == :certificate)
          "pass" -> where(base, [t], t.kind == :pass)
          _ -> base
        end

      selected = if edit_id, do: Repo.one(where(query, [t], t.id == ^edit_id))
      query = exclude(query, :order_by)

      query =
        if name in [nil, ""],
          do: query,
          else:
            where(
              query,
              [t],
              Ritmica.Search.contains_ci(t.name, ^String.trim(name))
            )

      ordered =
        case sort do
          "reverse" ->
            order_by(query, [t], desc: fragment("lower(?)", t.name), asc: t.id)

          "kind" ->
            order_by(query, [t], desc: t.kind, asc: t.name, asc: t.id)

          direction when direction in ["lowest", "highest"] ->
            order = if direction == "lowest", do: :asc_nulls_last, else: :desc_nulls_last

            order_by(query, [t], [
              {^order, coalesce(t.nominal_minor, t.price_minor)},
              t.name,
              t.id
            ])

          _ ->
            order_by(query, [t], [fragment("lower(?)", t.name), t.id])
        end

      result = Ritmica.ListPage.read(ordered, page)
      Ritmica.Money.Relations.rows(result.rows, :managed_types, {:company, org}, :benefit_type)
      Map.put(result, :selected, selected)
    end)
  end

  defp read_types(actor, org, branch, mode, read) do
    run(actor, org, if(branch, do: :finance, else: :shared_benefits), "FOR SHARE", fn member ->
      query =
        from(t in Type, where: t.organization_id == ^org, order_by: [asc: t.name, asc: t.id])

      if branch do
        with {:ok, _} <- Access.branch(member, branch) do
          scoped =
            if mode == :manage,
              do: LoyaltyScope.directory(query, branch),
              else: LoyaltyScope.available(query, branch)

          {:ok, read.(scoped)}
        end
      else
        {:ok, read.(where(query, [t], is_nil(t.owner_branch_id)))}
      end
    end)
  end

  def create(actor, org, key, attrs, terms),
    do: save(actor, org, nil, key, attrs, terms, nil, nil, :new)

  def save(actor, org, branch, key, attrs, terms, targets, id, revision) do
    run(actor, org, if(branch, do: :edit_branch, else: :shared_benefits), fn member ->
      with {:ok, ids} <- Ritmica.Access.BranchTargets.targets(member, branch, targets || []),
           {:ok, record} <- editable(org, branch, id) do
        changeset =
          record
          |> Ritmica.TextValidation.cast_text(
            attrs,
            [:kind, :name, :price_minor, :nominal_minor, :currency],
            name: 120
          )
          |> update_change(:name, &Ritmica.TextValidation.trim/1)
          |> validate_required([:kind, :name, :currency])
          |> validate_length(:name, max: 120)
          |> validate_format(:currency, ~r/\A[A-Z]{3}\z/)
          |> validate_number(:price_minor, greater_than: 0, less_than: 1_000_000_000_000)
          |> validate_number(:nominal_minor, greater_than: 0, less_than: 1_000_000_000_000)

        with {:ok, type} <- apply_action(changeset, :insert),
             {:ok, terms} <- validate_terms(actor, org, type, terms) do
          payload =
            if is_nil(targets),
              do: {actor, attrs, terms},
              else: {actor, branch, ids, id, revision, attrs, terms}

          # Preserve the original redemption policy when editing a legacy template.
          shared_sale =
            if id && is_nil(record.owner_branch_id),
              do: record.terms["all_branches"] == true,
              else:
                (is_nil(branch) and targets == []) or attrs[:shared] in [true, "true"] or
                  attrs["shared"] in [true, "true"]

          terms =
            if shared_sale,
              do: Map.put(terms, "all_branches", true),
              else: terms

          Command.run(
            org,
            "benefit_type.create",
            key,
            payload,
            fn ->
              with :ok <- Repo.check_revision(if(id, do: record), revision),
                   {:ok, scoped} <-
                     Ritmica.Payments.ProductChanges.prepare(
                       :benefit,
                       actor,
                       org,
                       branch,
                       put_change(changeset, :terms, terms),
                       attrs,
                       if(branch, do: [], else: ids)
                     ),
                   {:ok, item} <- Repo.insert_or_update(scoped),
                   {:ok, _} <-
                     Ritmica.Payments.ProductChanges.record(
                       :benefit,
                       actor,
                       org,
                       branch,
                       record,
                       item
                     ),
                   do: {:ok, [item.id]}
            end,
            &{:ok, &1}
          )
        end
      end
    end)
  end

  defp editable(org, branch, nil), do: {:ok, %Type{organization_id: org, owner_branch_id: branch}}

  defp editable(org, branch, id) do
    case Repo.get_by(from(t in Type, lock: "FOR UPDATE"), organization_id: org, id: id) do
      %{owner_branch_id: owner} = item when owner in [nil, branch] -> {:ok, item}
      _ -> {:error, :not_found}
    end
  end

  def issue(actor, org, branch_id, key, type_id, customer_id, sale_store, renewed_from \\ nil) do
    run(actor, org, :finance, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id),
           {:ok, %{branch_id: ^branch_id}} <- Customers.scoped_customer(member, customer_id),
           {:ok, type} <-
             Access.found(
               Repo.get_by(from(t in LoyaltyScope.available(Type, branch_id), lock: "FOR SHARE"),
                 id: type_id,
                 organization_id: org
               )
             ) do
        deliver(type, actor, org, key, customer_id, sale_store, renewed_from)
      else
        {:ok, _} -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp deliver(%Type{kind: :pass} = type, actor, org, key, customer, nil, nil) do
    Passes.issue(actor, org, key, customer, pass_terms(type))
  end

  defp deliver(
         %Type{kind: :pass, currency: "RUB", price_minor: price} = type,
         actor,
         org,
         key,
         customer,
         store,
         renewed_from
       )
       when is_integer(price) and is_integer(store) do
    terms = Map.put(pass_terms(type), :renewed_from_id, renewed_from)

    Payments.start_pass_sale(actor, org, key, customer, store, price, terms)
  end

  defp deliver(%Type{kind: :certificate} = type, actor, org, key, customer, payment, nil)
       when payment in [nil, :cash] do
    fields =
      ~w(partial combine minimum_minor maximum_minor service_ids branch_ids restore_studio restore_timely restore_late restore_no_show)a

    terms = Map.new(fields, &{&1, type.terms[Atom.to_string(&1)]})
    terms = Map.put(terms, :expires_on, as_date(type.terms["expires_on"]))

    terms =
      case redemption_branches(type) do
        nil -> terms
        ids -> Map.merge(terms, %{branch_ids: ids, shared_catalog: true})
      end

    case payment do
      :cash ->
        Certificates.sell(actor, org, key, customer, type.nominal_minor, type.currency, terms)

      nil ->
        Certificates.issue(actor, org, key, customer, type.nominal_minor, type.currency, terms)
    end
  end

  defp deliver(_, _, _, _, _, _, _), do: {:error, :sale_unavailable}

  defp validate_terms(_, org, %Type{kind: :pass}, terms), do: Passes.terms(org, terms)

  defp validate_terms(actor, org, %Type{kind: :certificate, nominal_minor: amount}, terms)
       when is_integer(amount), do: Certificates.preview_policy(actor, org, terms)

  defp validate_terms(_, _, _, _), do: {:error, :invalid_input}

  defp redemption_branches(%Type{
         owner_branch_id: nil,
         disabled_branch_ids: ids,
         branch_ids: [_ | _]
       })
       when is_list(ids), do: []

  defp redemption_branches(%Type{branch_ids: [_ | _] = ids}), do: ids
  defp redemption_branches(%Type{terms: %{"all_branches" => true}}), do: []
  defp redemption_branches(_), do: nil

  defp pass_terms(%Type{terms: terms} = type) do
    expiry =
      case DateTime.from_iso8601(terms["expires_at"] || "") do
        {:ok, date, _} -> date
        _ -> nil
      end

    %{
      benefit_type_id: type.id,
      visits: terms["visits"],
      service_id: terms["service_id"],
      expires_at: expiry,
      late_restore: terms["late_restore"],
      no_show_restore: terms["no_show_restore"]
    }
    |> Map.merge(
      case redemption_branches(type) do
        nil -> %{}
        ids -> %{branch_ids: ids}
      end
    )
  end

  defp as_date(value) do
    case Date.from_iso8601(value || "") do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp run(actor, org, action, lock \\ "FOR NO KEY UPDATE", fun) do
    Access.run_in_block(
      actor,
      org,
      action,
      :passes_and_gift_cards,
      fn member ->
        if member.role in [:owner, :admin], do: fun.(member), else: {:error, :forbidden}
      end,
      lock
    )
  end
end
