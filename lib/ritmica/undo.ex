defmodule Ritmica.Undo do
  @moduledoc "Short-lived, audited compensation for supported local edits."
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.{Access, Audit, Repo}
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
    prune_expired()

    Repo.transact(fn ->
      with :ok <- authorize(actor, organization_id, :service),
           {:ok, before} <- UndoService.snapshot(organization_id, subject_id),
           before_simple? = UndoService.simple?(organization_id, before),
           {:ok, saved} <- operation.(),
           :ok <- validate_result(:service, organization_id, subject_id, saved),
           {:ok, after_data} <- UndoService.snapshot(organization_id, saved.id) do
        if (is_nil(before) or before["branches"] == after_data["branches"]) and
             before_simple? and
             UndoService.simple?(organization_id, after_data) do
          with {:ok, token} <-
                 receipt(actor, organization_id, :service, saved.id, before, after_data) do
            {:ok, %{value: saved, token: token}}
          end
        else
          {:ok, %{value: saved, token: nil}}
        end
      end
    end)
  end

  def run(actor, organization_id, kind, subject_id, operation)
      when kind in [:category, :branch, :operator_branch, :organization_name] and
             is_integer(actor) and
             is_integer(organization_id) and (is_integer(subject_id) or is_nil(subject_id)) and
             is_function(operation, 0) do
    prune_expired()

    Repo.transact(fn ->
      with :ok <- authorize_run(actor, organization_id, kind, subject_id),
           {:ok, before} <- snapshot(kind, organization_id, subject_id),
           :ok <- authorize_scope(actor, organization_id, kind, before),
           {:ok, saved} <- operation.(),
           :ok <- validate_result(kind, organization_id, subject_id, saved),
           {:ok, after_data} <- snapshot(kind, organization_id, saved.id),
           :ok <- authorize_scope(actor, organization_id, kind, after_data),
           {:ok, token} <- receipt(actor, organization_id, kind, saved.id, before, after_data) do
        {:ok, %{value: saved, token: token}}
      end
    end)
  end

  def run(_, _, _, _, _), do: {:error, :unsupported_undo}

  @doc "Undo once while the original actor retains permission and the record is unchanged."
  def apply(actor, token) when is_integer(actor) and is_binary(token) do
    prune_expired()

    Repo.transact(fn ->
      digest = :crypto.hash(:sha256, token)

      receipt =
        Repo.one(from(r in __MODULE__, where: r.token_digest == ^digest, lock: "FOR UPDATE"))

      with {:ok, receipt} <- valid_receipt(receipt, actor),
           :ok <- authorize_receipt(actor, receipt),
           :ok <-
             authorize_scope(
               actor,
               receipt.organization_id,
               String.to_existing_atom(receipt.kind),
               receipt.after
             ),
           {:ok, current} <- locked_snapshot(receipt),
           :ok <- same?(current, receipt.after),
           {:ok, _} <- restore(receipt, current),
           {:ok, _} <-
             Audit.record(
               actor,
               receipt.organization_id,
               "#{receipt.kind}.undo",
               receipt.subject_id
             ),
           {:ok, _} <- Repo.delete(receipt) do
        {:ok, :undone}
      end
    end)
  end

  def apply(_, _), do: {:error, :undo_unavailable}

  defp authorize_run(actor, org, :branch, nil),
    do: Access.authorize(actor, org, :manage) |> permission()

  defp authorize_run(actor, org, kind, _), do: authorize(actor, org, kind)

  defp authorize_receipt(actor, %{kind: "branch", before: nil, organization_id: org}),
    do: Access.authorize(actor, org, :manage) |> permission()

  defp authorize_receipt(actor, receipt),
    do: authorize(actor, receipt.organization_id, String.to_existing_atom(receipt.kind))

  defp authorize(actor, organization_id, :category),
    do: Access.authorize(actor, organization_id, :edit_branch) |> permission()

  defp authorize(actor, organization_id, :service),
    do: Access.authorize(actor, organization_id, :network_catalog) |> permission()

  defp authorize(actor, organization_id, :branch),
    do: Access.authorize(actor, organization_id, :edit_branch) |> permission()

  defp authorize(actor, _organization_id, :operator_branch), do: Access.operator(actor)

  defp authorize(actor, organization_id, :organization_name),
    do: Access.authorize(actor, organization_id, :manage) |> permission()

  defp authorize_scope(actor, org, :category, %{"owner_branch_id" => nil}),
    do: Access.authorize(actor, org, :network_catalog) |> permission()

  defp authorize_scope(actor, org, :category, %{"owner_branch_id" => branch_id}) do
    with {:ok, member} <- Access.authorize(actor, org, :edit_branch),
         true <- Repo.exists?(from(b in Access.branches(member), where: b.id == ^branch_id)) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  defp authorize_scope(actor, org, :branch, %{"id" => branch_id}) do
    with {:ok, member} <- Access.authorize(actor, org, :edit_branch),
         true <- Repo.exists?(from(b in Access.branches(member), where: b.id == ^branch_id)) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  defp authorize_scope(_, _, :operator_branch, _), do: :ok

  defp authorize_scope(_, _, _, nil), do: :ok
  defp authorize_scope(_, _, _, _), do: :ok

  defp permission({:ok, _}), do: :ok
  defp permission(error), do: error

  @doc "Delete expired receipts and their snapshots. Also called when issuing or applying receipts."
  def prune_expired do
    Repo.delete_all(from(r in __MODULE__, where: r.expires_at <= ^DateTime.utc_now()))
  end

  defp valid_receipt(nil, _), do: {:error, :undo_unavailable}

  defp valid_receipt(%{actor_id: actor, used_at: nil} = receipt, actor) do
    if DateTime.compare(receipt.expires_at, DateTime.utc_now()) == :gt,
      do: {:ok, receipt},
      else: {:error, :undo_expired}
  end

  defp valid_receipt(_, _), do: {:error, :undo_unavailable}

  defp snapshot(:category, _organization_id, nil), do: {:ok, nil}

  defp snapshot(:category, organization_id, id) do
    case Repo.one(
           from(c in Category,
             where: c.id == ^id and c.organization_id == ^organization_id,
             lock: "FOR NO KEY UPDATE"
           )
         ) do
      nil -> {:error, :not_found}
      category -> {:ok, category_data(category)}
    end
  end

  defp snapshot(:operator_branch, org, id), do: snapshot(:branch, org, id)

  defp snapshot(:branch, _organization_id, nil), do: {:ok, nil}

  defp snapshot(:branch, organization_id, id) do
    case Repo.one(
           from(b in Branch,
             where: b.id == ^id and b.organization_id == ^organization_id,
             select_merge: %{logo_data: b.logo_data, description: b.description},
             lock: "FOR NO KEY UPDATE"
           )
         ) do
      nil -> {:error, :not_found}
      branch -> {:ok, branch_data(branch)}
    end
  end

  defp snapshot(:organization_name, org, org) do
    case Repo.one(from(o in Organization, where: o.id == ^org, lock: "FOR NO KEY UPDATE")) do
      nil ->
        {:error, :not_found}

      organization ->
        {:ok, %{"name" => organization.name, "revision" => Repo.revision(organization)}}
    end
  end

  defp snapshot(_, _, _), do: {:error, :unsupported_undo}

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
      :booking_step_minutes,
      :booking_horizon_days,
      :booking_notice_minutes,
      :cancellation_notice_minutes
    ])
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
    |> Map.put("revision", Repo.revision(branch))
  end

  defp validate_result(:category, organization_id, subject_id, %Category{} = saved) do
    if saved.organization_id == organization_id and (is_nil(subject_id) or saved.id == subject_id),
      do: :ok,
      else: {:error, :unsupported_undo}
  end

  defp validate_result(:service, organization_id, subject_id, %Service{} = saved) do
    if saved.organization_id == organization_id and (is_nil(subject_id) or saved.id == subject_id),
      do: :ok,
      else: {:error, :unsupported_undo}
  end

  defp validate_result(:operator_branch, org, id, saved),
    do: validate_result(:branch, org, id, saved)

  defp validate_result(:branch, organization_id, subject_id, %Branch{} = saved) do
    if saved.organization_id == organization_id and (is_nil(subject_id) or saved.id == subject_id),
      do: :ok,
      else: {:error, :unsupported_undo}
  end

  defp validate_result(:organization_name, org, org, %Organization{id: org}), do: :ok

  defp validate_result(_, _, _, _), do: {:error, :unsupported_undo}

  defp receipt(actor, organization_id, kind, id, before, after_data) do
    token = Ritmica.Workplace.random_token()

    case Repo.insert(%__MODULE__{
           token_digest: :crypto.hash(:sha256, token),
           actor_id: actor,
           organization_id: organization_id,
           kind: Atom.to_string(kind),
           subject_id: id,
           before: before,
           after: after_data,
           expires_at: DateTime.add(DateTime.utc_now(), @lifetime_seconds)
         }) do
      {:ok, _} -> {:ok, token}
      error -> error
    end
  end

  defp locked_snapshot(%{kind: "category", organization_id: org, subject_id: id}) do
    case Repo.one(
           from(c in Category,
             where: c.id == ^id and c.organization_id == ^org,
             lock: "FOR UPDATE"
           )
         ) do
      nil -> {:error, :undo_conflict}
      category -> {:ok, category}
    end
  end

  defp locked_snapshot(%{kind: "service", organization_id: org, subject_id: id}) do
    case UndoService.snapshot(org, id, "FOR UPDATE") do
      {:error, :not_found} -> {:error, :undo_conflict}
      result -> result
    end
  end

  defp locked_snapshot(%{kind: kind, organization_id: org, subject_id: id})
       when kind in ["branch", "operator_branch"] do
    case Repo.one(
           from(b in Branch,
             where: b.id == ^id and b.organization_id == ^org,
             lock: "FOR UPDATE",
             select_merge: %{logo_data: b.logo_data, description: b.description}
           )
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

  defp same?(%Branch{} = current, expected), do: compare_data(branch_data(current), expected)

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

  defp restore(%{kind: "category", before: nil, organization_id: org}, %Category{} = category) do
    if Repo.exists?(
         from(s in Ritmica.Catalog.Service,
           where: s.organization_id == ^org and s.category_id == ^category.id
         )
       ) do
      {:error, :undo_has_dependencies}
    else
      category
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.foreign_key_constraint(:id, name: :services_category_id_fkey)
      |> Repo.delete()
      |> case do
        {:error, %Ecto.Changeset{}} -> {:error, :undo_has_dependencies}
        result -> result
      end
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
    with false <- branch.default,
         :ok <- lock_soft_reference_tables(),
         false <-
           Repo.exists?(
             from(h in "online_booking_hours", where: field(h, :branch_id) == ^branch.id)
           ),
         false <- branch_in_array?(branch),
         {:ok, deleted} <- delete_unreferenced_branch(branch) do
      {:ok, deleted}
    else
      true -> {:error, :undo_has_dependencies}
      error -> error
    end
  end

  defp restore(%{kind: kind, before: before}, %Branch{} = branch)
       when kind in ["branch", "operator_branch"] do
    changes =
      before
      |> Map.take(
        ~w(name address phone time_zone logo_data description booking_step_minutes booking_horizon_days booking_notice_minutes cancellation_notice_minutes)
      )

    with {:ok, restored} <- branch |> Branch.changeset(changes) |> Repo.update() do
      if branch.time_zone != restored.time_zone,
        do: Ritmica.Scheduling.Projection.invalidate_branch(branch.id),
        else: :ok

      {:ok, restored}
    end
  end

  # These tables hold branch identifiers outside foreign keys. A SHARE lock serializes
  # their current writes with the dependency check and deletion in this transaction.
  defp lock_soft_reference_tables do
    case Repo.query(
           "LOCK TABLE benefit_types, bookings, gift_certificates, promotions, publications, publication_versions, service_categories, visit_passes, online_booking_hours IN SHARE MODE"
         ) do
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
        )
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
          "SELECT EXISTS (SELECT 1 FROM #{table} WHERE organization_id = $1 AND COALESCE(#{column}->'branch_ids', '[]'::jsonb) @> jsonb_build_array($2::bigint))"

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
