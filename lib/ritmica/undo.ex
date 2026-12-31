defmodule Ritmica.Undo do
  @moduledoc "Short-lived, audited compensation for supported local edits."
  import Ecto.Query
  import Kernel, except: [apply: 3]
  alias Ritmica.{Access, Audit, OrganizationStorage, Repo}
  alias Ritmica.Undo.Receipt
  alias Ritmica.Catalog.UndoCategory
  alias Ritmica.Organizations.UndoProfile
  @doc "Run a supported edit and issue a receipt in the same transaction."
  def run(actor, organization_id, :service, subject_id, operation)
      when is_integer(actor) and is_integer(organization_id) and
             (is_integer(subject_id) or is_nil(subject_id)) and is_function(operation, 0) do
    Ritmica.UndoService.run(actor, organization_id, subject_id, operation)
  end

  def run(actor, organization_id, kind, subject_id, operation)
      when kind in [:category, :branch, :operator_branch, :organization_name] and
             is_integer(actor) and
             is_integer(organization_id) and (is_integer(subject_id) or is_nil(subject_id)) and
             is_function(operation, 0) do
    OrganizationStorage.for_organization(organization_id, fn context ->
      prefix = OrganizationStorage.prefix(context)
      Receipt.prune_expired(context)

      Audit.with_source(:account, actor, fn ->
        with :ok <- authorize_run(actor, organization_id, kind, subject_id, prefix),
             {:ok, before} <- snapshot(kind, organization_id, subject_id, prefix),
             :ok <- authorize_scope(actor, organization_id, kind, before, prefix),
             {:ok, saved} <- operation.(),
             :ok <- validate_result(kind, organization_id, subject_id, saved, prefix),
             {:ok, after_data} <- snapshot(kind, organization_id, saved.id, prefix),
             :ok <- authorize_scope(actor, organization_id, kind, after_data, prefix),
             {:ok, token} <-
               Receipt.issue(actor, organization_id, kind, saved.id, before, after_data, prefix) do
          {:ok, %{value: saved, token: token}}
        end
      end)
    end)
  end

  def run(_, _, _, _, _), do: {:error, :unsupported_undo}

  @doc "Undo once while the original actor retains permission and the record is unchanged."
  def apply(actor, token) when is_integer(actor) and is_binary(token) do
    with {:ok, org} <- Receipt.organization(actor, token), do: apply(actor, org, token)
  end

  def apply(_, _), do: {:error, :undo_unavailable}

  def apply(actor, org, token) when is_integer(actor) and is_integer(org) and is_binary(token) do
    Receipt.consume(actor, org, token, fn receipt, prefix ->
      with kind <- String.to_existing_atom(receipt.kind),
           :ok <-
             authorize_run(actor, org, kind, if(receipt.before, do: receipt.subject_id), prefix),
           :ok <- authorize_scope(actor, org, kind, receipt.after, prefix),
           do: compensate(receipt)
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
      if Ritmica.RelationRead.enabled?(:d) do
        q = %{key: {:setup, :undo_location}, scope: :company}

        Ritmica.RelationRead.exists(
          Ritmica.Setup.RelationDirectory,
          q,
          {:account, actor},
          {:location, branch_id},
          true
        )
      else
        :ok
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  defp permission({:ok, _}), do: :ok
  defp permission(error), do: error

  defdelegate prune_expired(context), to: Receipt

  defp snapshot(kind, _organization_id, nil, _prefix)
       when kind in [:category, :branch, :operator_branch],
       do: {:ok, nil}

  defp snapshot(:category, org, id, prefix), do: UndoCategory.snapshot(:category, org, id, prefix)
  defp snapshot(kind, org, id, prefix), do: UndoProfile.snapshot(kind, org, id, prefix)

  defp validate_result(:category, org, id, saved, prefix),
    do: UndoCategory.validate_result(:category, org, id, saved, prefix)

  defp validate_result(kind, org, id, saved, prefix),
    do: UndoProfile.validate_result(kind, org, id, saved, prefix)

  defp compensate(%{kind: "category"} = receipt), do: UndoCategory.compensate(receipt)
  defp compensate(%{kind: "service"} = receipt), do: Ritmica.UndoService.compensate(receipt)

  defp compensate(receipt) do
    case UndoProfile.compensate(receipt) do
      {:ok, {:calendar_changed, branch}} ->
        Ritmica.Scheduling.invalidate_branch(branch)
        {:ok, branch}

      result ->
        result
    end
  end
end
