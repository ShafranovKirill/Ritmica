defmodule Ritmica.Undo do
  @moduledoc "Short-lived, audited compensation for supported local edits."
  use Ecto.Schema
  import Ecto.Query
  import Kernel, except: [apply: 3]
  alias Ritmica.{Access, Audit, OrganizationStorage, Repo}
  alias Ritmica.Catalog.Category
  alias Ritmica.Catalog.Service
  alias Ritmica.UndoService
  alias Ritmica.Organizations.{Branch, Organization}

  @lifetime_seconds 30

  schema "undo_receipts" do
    field(:token_digest, :binary, redact: true)
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:kind, :string)
    field(:subject_id, :id)
    field(:before, :map)
    field(:after, :map)
    field(:expires_at, :utc_datetime_usec)
    field(:used_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "Run a supported edit and issue a receipt in the same transaction."
  def run(actor, organization_id, :service, subject_id, operation)
      when is_integer(actor) and is_integer(organization_id) and
             (is_integer(subject_id) or is_nil(subject_id)) and is_function(operation, 0) do
    OrganizationStorage.for_organization(organization_id, fn context ->
      prefix = OrganizationStorage.prefix(context)
      prune_expired(context)

      Audit.with_source(:account, actor, fn ->
        with :ok <- authorize(actor, organization_id, :service, prefix),
             {:ok, before} <- UndoService.snapshot(organization_id, subject_id, prefix),
             before_simple? = UndoService.simple?(organization_id, before, prefix),
             {:ok, saved} <- operation.(),
             :ok <- validate_result(:service, organization_id, subject_id, saved, prefix),
             {:ok, after_data} <- UndoService.snapshot(organization_id, saved.id, prefix) do
          if (is_nil(before) or before["branches"] == after_data["branches"]) and
               before_simple? and
               UndoService.simple?(organization_id, after_data, prefix) do
            with {:ok, token} <-
                   receipt(actor, organization_id, :service, saved.id, before, after_data, prefix) do
              {:ok, %{value: saved, token: token}}
            end
          else
            {:ok, %{value: saved, token: nil}}
          end
        end
      end)
    end)
  end

  def run(actor, organization_id, kind, subject_id, operation)
      when kind in [:category, :branch, :operator_branch, :organization_name] and
             is_integer(actor) and
             is_integer(organization_id) and (is_integer(subject_id) or is_nil(subject_id)) and
             is_function(operation, 0) do
    OrganizationStorage.for_organization(organization_id, fn context ->
      prefix = OrganizationStorage.prefix(context)
      prune_expired(context)

      Audit.with_source(:account, actor, fn ->
        with :ok <- authorize_run(actor, organization_id, kind, subject_id, prefix),
             {:ok, before} <- snapshot(kind, organization_id, subject_id, prefix),
             :ok <- authorize_scope(actor, organization_id, kind, before, prefix),
             {:ok, saved} <- operation.(),
             :ok <- validate_result(kind, organization_id, subject_id, saved, prefix),
             {:ok, after_data} <- snapshot(kind, organization_id, saved.id, prefix),
             :ok <- authorize_scope(actor, organization_id, kind, after_data, prefix),
             {:ok, token} <-
               receipt(actor, organization_id, kind, saved.id, before, after_data, prefix) do
          {:ok, %{value: saved, token: token}}
        end
      end)
    end)
  end

  def run(_, _, _, _, _), do: {:error, :unsupported_undo}

  @doc "Undo once while the original actor retains permission and the record is unchanged."
  def apply(actor, token) when is_integer(actor) and is_binary(token) do
    digest = :crypto.hash(:sha256, token)

    case Repo.one(
           from(r in __MODULE__,
             where: r.actor_id == ^actor and r.token_digest == ^digest,
             select: r.organization_id
           ),
           prefix: "public"
         ) do
      nil -> {:error, :undo_unavailable}
      org -> apply(actor, org, token)
    end
  end

  def apply(_, _), do: {:error, :undo_unavailable}

  def apply(actor, org, token) when is_integer(actor) and is_integer(org) and is_binary(token) do
    digest = :crypto.hash(:sha256, token)

    OrganizationStorage.for_organization(org, fn context ->
      prefix = OrganizationStorage.prefix(context)

      Audit.with_source(:account, actor, fn ->
        receipt =
          Repo.one(
            from(r in __MODULE__,
              where:
                r.organization_id == ^org and r.actor_id == ^actor and r.token_digest == ^digest,
              lock: "FOR UPDATE"
            ),
            prefix: prefix
          )

        with {:ok, receipt} <- valid_receipt(receipt, actor),
             kind = String.to_existing_atom(receipt.kind),
             :ok <-
               authorize_run(actor, org, kind, if(receipt.before, do: receipt.subject_id), prefix),
             :ok <- authorize_scope(actor, org, kind, receipt.after, prefix),
             {:ok, current} <- locked_snapshot(receipt),
             :ok <- same?(current, receipt.after),
             {:ok, _} <- restore(receipt, current),
             {:ok, _} <-
               Audit.record(actor, org, "#{receipt.kind}.undo", receipt.subject_id, nil, nil,
                 prefix: prefix
               ),
             {:ok, _} <- Repo.delete(receipt) do
          {:ok, :undone}
        end
      end)
    end)
  end

  def apply(_, _, _), do: {:error, :undo_unavailable}

  defp authorize_run(actor, org, :branch, nil, prefix),
    do: Access.authorize(actor, org, :manage_branches, prefix) |> permission()

  defp authorize_run(actor, org, kind, _, prefix), do: authorize(actor, org, kind, prefix)

  defp authorize(actor, org, :branch, prefix),
    do: Access.authorize(actor, org, :branch_settings, prefix) |> permission()

  defp authorize(actor, org, :category, prefix),
    do: Access.authorize(actor, org, :edit_branch, prefix) |> permission()

  defp authorize(actor, org, :service, prefix),
    do: Access.authorize(actor, org, :network_catalog, prefix) |> permission()

  defp authorize(actor, _org, :operator_branch, _), do: Access.operator(actor)

  defp authorize(actor, org, :organization_name, prefix),
    do: Access.authorize(actor, org, :edit_organization, prefix) |> permission()

  defp authorize_scope(actor, org, :category, %{"owner_branch_id" => nil}, prefix),
    do: Access.authorize(actor, org, :network_catalog, prefix) |> permission()

  defp authorize_scope(actor, org, :category, %{"owner_branch_id" => branch_id}, prefix),
    do: authorize_branch(actor, org, branch_id, prefix)

  defp authorize_scope(actor, org, :branch, %{"id" => branch_id}, prefix),
    do: authorize_branch(actor, org, branch_id, prefix, :branch_settings)

  defp authorize_scope(_, _, _, _, _), do: :ok

  defp authorize_branch(actor, org, branch_id, prefix, action \\ :edit_branch) do
    with {:ok, member} <- Access.authorize(actor, org, action, prefix),
         true <-
           Repo.exists?(from(b in Access.branches(member), where: b.id == ^branch_id),
             prefix: prefix
           ) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  defp permission({:ok, _}), do: :ok
  defp permission(error), do: error

  @doc "Delete expired receipts and their snapshots under the locked organization route."
  def prune_expired(context) do
    from(r in __MODULE__, where: r.expires_at <= ^DateTime.utc_now())
    |> then(&OrganizationStorage.scope(context, &1))
    |> Repo.delete_all()
  end

  defp valid_receipt(nil, _), do: {:error, :undo_unavailable}

  defp valid_receipt(%{actor_id: actor, used_at: nil} = receipt, actor) do
    if DateTime.compare(receipt.expires_at, DateTime.utc_now()) == :gt,
      do: {:ok, receipt},
      else: {:error, :undo_expired}
  end

  defp valid_receipt(_, _), do: {:error, :undo_unavailable}

  defp snapshot(kind, _organization_id, nil, _prefix) when kind in [:category, :branch],
    do: {:ok, nil}

  defp snapshot(:category, organization_id, id, prefix) do
    case Repo.one(
           from(c in Category,
             where: c.id == ^id and c.organization_id == ^organization_id,
             lock: "FOR NO KEY UPDATE"
           ),
           prefix: prefix
         ) do
      nil -> {:error, :not_found}
      category -> {:ok, category_data(category)}
    end
  end

  defp snapshot(:operator_branch, org, id, prefix), do: snapshot(:branch, org, id, prefix)

  defp snapshot(:branch, organization_id, id, prefix) do
    case Repo.one(
           from(b in Branch,
             where: b.id == ^id and b.organization_id == ^organization_id,
             select_merge: %{
               logo_data: b.logo_data,
               description: b.description,
               opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)
             },
             lock: "FOR NO KEY UPDATE"
           ),
           prefix: prefix
         ) do
      nil ->
        {:error, :not_found}

      branch ->
        {:ok,
         Map.put(
           branch_data(branch),
           "path",
           Ritmica.SiteAddresses.locked_branch_path(organization_id, id)
         )}
    end
  end

  defp snapshot(:organization_name, org, org, _) do
    case Repo.one(from(o in Organization, where: o.id == ^org, lock: "FOR NO KEY UPDATE")) do
      nil ->
        {:error, :not_found}

      organization ->
        {:ok, %{"name" => organization.name, "revision" => Repo.revision(organization)}}
    end
  end

  defp snapshot(_, _, _, _), do: {:error, :unsupported_undo}

  defp category_data(category) do
    %{
      "name" => category.name,
      "position" => category.position,
      "branch_ids" => category.branch_ids,
      "owner_branch_id" => category.owner_branch_id,
      "revision" => Repo.revision(category)
    }
  end

  defp branch_data(branch) do
    Map.take(branch, [
      :id,
      :name,
      :address,
      :phone,
      :time_zone,
      :logo_data,
      :description,
      :default,
      :opening_hours,
      :booking_step_minutes,
      :booking_horizon_days,
      :booking_notice_minutes,
      :cancellation_notice_minutes
    ])
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
    |> Map.put("revision", Repo.revision(branch))
  end

  @subjects %{category: Category, service: Service, branch: Branch, operator_branch: Branch}
  defp validate_result(kind, organization_id, subject_id, %{__struct__: type} = saved, prefix)
       when :erlang.map_get(kind, @subjects) == type do
    if saved.organization_id == organization_id and
         (is_nil(subject_id) or saved.id == subject_id) and
         (Ecto.get_meta(saved, :prefix) || "public") == prefix,
       do: :ok,
       else: {:error, :unsupported_undo}
  end

  defp validate_result(:organization_name, org, org, %Organization{id: org}, _), do: :ok

  defp validate_result(_, _, _, _, _), do: {:error, :unsupported_undo}

  defp receipt(actor, organization_id, kind, id, before, after_data, prefix) do
    token = Ritmica.Workplace.random_token()

    case Repo.insert(
           %__MODULE__{
             token_digest: :crypto.hash(:sha256, token),
             actor_id: actor,
             organization_id: organization_id,
             kind: Atom.to_string(kind),
             subject_id: id,
             before: before,
             after: after_data,
             expires_at: DateTime.add(DateTime.utc_now(), @lifetime_seconds)
           },
           prefix: prefix
         ) do
      {:ok, _} -> {:ok, token}
      error -> error
    end
  end

  defp locked_snapshot(%{kind: "category", organization_id: org, subject_id: id} = receipt) do
    case Repo.one(
           from(c in Category,
             where: c.id == ^id and c.organization_id == ^org,
             lock: "FOR UPDATE"
           ),
           prefix: Ecto.get_meta(receipt, :prefix)
         ) do
      nil -> {:error, :undo_conflict}
      category -> {:ok, category}
    end
  end

  defp locked_snapshot(%{kind: "service", organization_id: org, subject_id: id} = receipt) do
    case UndoService.snapshot(org, id, Ecto.get_meta(receipt, :prefix), "FOR UPDATE") do
      {:error, :not_found} -> {:error, :undo_conflict}
      result -> result
    end
  end

  defp locked_snapshot(%{kind: kind, organization_id: org, subject_id: id} = receipt)
       when kind in ["branch", "operator_branch"] do
    case Repo.one(
           from(b in Branch,
             where: b.id == ^id and b.organization_id == ^org,
             lock: "FOR UPDATE",
             select_merge: %{
               logo_data: b.logo_data,
               description: b.description,
               opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)
             }
           ),
           prefix: Ecto.get_meta(receipt, :prefix)
         ) do
      nil -> {:error, :undo_conflict}
      branch -> {:ok, branch}
    end
  end

  defp locked_snapshot(%{kind: "organization_name", organization_id: org, subject_id: org}) do
    case Repo.one(from(o in Organization, where: o.id == ^org, lock: "FOR UPDATE")) do
      nil -> {:error, :undo_conflict}
      organization -> {:ok, organization}
    end
  end

  defp same?(%Category{} = current, expected), do: compare_data(category_data(current), expected)

  defp same?(%{"service" => _} = current, expected), do: compare_data(current, expected)

  defp same?(%Branch{} = current, expected) do
    actual = branch_data(current)

    actual =
      if Map.has_key?(expected, "path") do
        Map.put(
          actual,
          "path",
          Ritmica.SiteAddresses.locked_branch_path(current.organization_id, current.id)
        )
      else
        actual
      end

    compare_data(actual, Map.put_new(expected, "opening_hours", nil))
  end

  defp same?(%Organization{} = current, expected),
    do: compare_data(%{"name" => current.name, "revision" => Repo.revision(current)}, expected)

  defp compare_data(actual, expected) do
    if actual == expected, do: :ok, else: {:error, :undo_conflict}
  end

  defp restore(%{kind: "organization_name", before: before}, %Organization{} = organization) do
    organization |> Ritmica.Organizations.name_changeset(%{name: before["name"]}) |> Repo.update()
  end

  defp restore(%{kind: "service"} = receipt, %{"service" => _} = current),
    do: UndoService.restore(receipt, current)

  defp restore(%{kind: "category", before: nil}, %Category{} = category) do
    case Ritmica.Catalog.delete_unused_category(category) do
      {:error, reason} when reason in [:category_in_use, :category_in_form] ->
        {:error, :undo_has_dependencies}

      result ->
        result
    end
  end

  defp restore(%{kind: "category", before: before}, %Category{} = category) do
    category
    |> Category.changeset(%{name: before["name"]})
    |> Ecto.Changeset.change(
      position: before["position"],
      branch_ids: before["branch_ids"],
      owner_branch_id: before["owner_branch_id"]
    )
    |> Repo.update()
  end

  defp restore(%{kind: kind, before: nil}, %Branch{} = branch)
       when kind in ["branch", "operator_branch"] do
    prefix = Ecto.get_meta(branch, :prefix)

    with false <- branch.default,
         false <-
           Repo.exists?(from(p in branch_paths(branch), where: not is_nil(p.first_published_at))),
         :ok <- lock_soft_reference_tables(prefix),
         false <-
           Repo.exists?(
             from(h in "online_booking_hours", where: field(h, :branch_id) == ^branch.id),
             prefix: prefix
           ),
         false <- branch_in_array?(branch),
         {:ok, deleted} <- delete_unreferenced_branch(branch),
         {:ok, :released} <-
           OrganizationStorage.run(branch.organization_id, fn ->
             with :ok <-
                    Ritmica.SiteAddresses.delete_unpublished_branch_path(
                      branch.organization_id,
                      branch.id
                    ),
                  do: {:ok, :released}
           end) do
      {:ok, deleted}
    else
      true -> {:error, :undo_has_dependencies}
      error -> error
    end
  end

  defp restore(%{kind: kind, before: before, after: after_data}, %Branch{} = branch)
       when kind in ["branch", "operator_branch"] do
    changes =
      before
      |> Map.take(
        ~w(name address phone time_zone logo_data description opening_hours booking_step_minutes booking_horizon_days booking_notice_minutes cancellation_notice_minutes)
      )

    with :ok <- restore_branch_path(branch, before["path"], after_data["path"]),
         {:ok, restored} <- branch |> Branch.changeset(changes) |> Repo.update() do
      if branch.time_zone != restored.time_zone,
        do: Ritmica.Scheduling.Projection.invalidate_branch(restored),
        else: :ok

      {:ok, restored}
    end
  end

  defp restore_branch_path(_, path, path), do: :ok

  defp restore_branch_path(branch, previous, expected) do
    case Ritmica.SiteAddresses.update_branch_path(
           branch.organization_id,
           branch.id,
           previous,
           expected
         ) do
      {:ok, _} -> :ok
      _ -> {:error, :undo_conflict}
    end
  end

  defp branch_paths(branch) do
    from(p in "organization_branch_paths",
      prefix: "platform",
      where: p.organization_id == ^branch.organization_id and p.branch_id == ^branch.id
    )
  end

  # These tables hold branch identifiers outside foreign keys. A SHARE lock serializes
  # their current writes with the dependency check and deletion in this transaction.
  defp lock_soft_reference_tables(prefix) do
    tables =
      Enum.map_join(
        ~w(benefit_types bookings gift_certificates promotions publications publication_versions service_categories visit_passes online_booking_hours),
        ", ",
        &"#{prefix}.#{&1}"
      )

    case Repo.query("LOCK TABLE #{tables} IN SHARE MODE") do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp branch_in_array?(branch) do
    Enum.any?(~w(service_categories visit_passes benefit_types promotions), fn table ->
      Repo.exists?(
        from(row in table,
          where:
            field(row, :organization_id) == ^branch.organization_id and
              ^branch.id in field(row, :branch_ids)
        ),
        prefix: Ecto.get_meta(branch, :prefix)
      )
    end) or
      Enum.any?(~w(benefit_types promotions), fn table ->
        Repo.exists?(
          from(row in table,
            where:
              field(row, :organization_id) == ^branch.organization_id and
                ^branch.id in field(row, :disabled_branch_ids)
          ),
          prefix: Ecto.get_meta(branch, :prefix)
        )
      end) or branch_in_json?(branch)
  end

  defp branch_in_json?(branch) do
    Enum.any?(
      [
        {"publications", "draft"},
        {"publication_versions", "content"},
        {"gift_certificates", "policy"},
        {"bookings", "terms"}
      ],
      fn {table, column} ->
        query =
          "SELECT EXISTS (SELECT 1 FROM #{Ecto.get_meta(branch, :prefix)}.#{table} WHERE organization_id = $1 AND COALESCE(#{column}->'branch_ids', '[]'::jsonb) @> jsonb_build_array($2::bigint))"

        {:ok, %{rows: [[found?]]}} = Repo.query(query, [branch.organization_id, branch.id])
        found?
      end
    )
  end

  defp delete_unreferenced_branch(branch) do
    constraints = ~w(
      invitation_branches_branch_id_fkey membership_branches_branch_id_fkey
      performer_branches_branch_id_fkey customers_branch_id_fkey notes_branch_id_fkey
      class_series_branch_id_fkey bookings_branch_id_fkey wait_entries_branch_id_fkey
      gift_certificates_account_branch_id_fkey shift_cancellations_branch_id_fkey
      payroll_statements_branch_id_fkey data_exchange_files_branch_id_fkey
      onboarding_drafts_branch_id_fkey services_owner_branch_id_fkey
      service_branches_branch_id_fkey audit_events_branch_id_fkey
      service_categories_owner_branch_id_fkey benefit_types_owner_branch_id_fkey
      promotions_owner_branch_id_fkey booking_series_templates_branch_id_fkey
      booking_reservations_branch_id_fkey
    )

    changeset =
      Enum.reduce(constraints, Ecto.Changeset.change(branch), fn name, changeset ->
        Ecto.Changeset.foreign_key_constraint(changeset, :id, name: name)
      end)

    case Repo.delete(changeset) do
      {:error, %Ecto.Changeset{}} -> {:error, :undo_has_dependencies}
      result -> result
    end
  end
end
