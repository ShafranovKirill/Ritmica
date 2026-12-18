defmodule Ritmica.Organizations.Creation do
  @moduledoc false
  import Ecto.Changeset
  alias Ritmica.Access
  alias Ritmica.Audit
  alias Ritmica.Repo
  alias Ritmica.OrganizationStorage
  alias Ritmica.SiteAddresses
  alias Ritmica.Spaces
  alias Ritmica.Organizations.Branch
  alias Ritmica.Organizations.Organization
  import Ritmica.Organizations.Directory, only: [fingerprint: 1]
  defp space_drafts(attrs), do: Map.get(attrs, :spaces, Map.get(attrs, "spaces"))

  def create(actor, key, attrs, first_branch)
      when is_binary(key) and byte_size(key) in 1..120 do
    Access.run_operator(actor, fn ->
      organization =
        Organization.changeset(%Organization{created_by_id: actor, creation_key: key}, attrs)

      branch = Branch.changeset(%Branch{default: true}, first_branch)

      label = attrs[:subdomain] || attrs["subdomain"]

      with {:ok, draft} <- apply_action(organization, :insert),
           {:ok, branch_data} <- apply_action(branch, :insert),
           {:ok, host} <-
             SiteAddresses.subdomain_host(label || draft.slug) do
        legacy_fields =
          {draft.name, draft.slug, branch_data.name, branch_data.time_zone, branch_data.address}

        details = {legacy_fields, host, branch.changes}
        drafts = space_drafts(first_branch)
        details = if is_nil(drafts), do: details, else: {details, drafts}
        # Historical requests implicitly used Pro. Preserve their replay keys.
        fingerprint = fingerprint(if draft.mode == :pro, do: details, else: {draft.mode, details})
        previous = if is_nil(label) and draft.mode == :pro, do: fingerprint(legacy_fields)
        draft = put_change(organization, :creation_fingerprint, fingerprint)
        SiteAddresses.lock_creation_hosts(get_field(draft, :slug), host)

        # A simultaneous retry can hit either the creation key or the slug.
        # Handle both indexes without aborting the transaction before replay.
        case Repo.insert(draft, on_conflict: :nothing) do
          {:ok, %{id: nil}} -> replay_creation(actor, key, fingerprint, previous, draft)
          {:ok, organization} -> finish_creation(organization, actor, {branch, drafts}, host)
          error -> error
        end
      end
    end)
  end

  def create(_, _, _, _), do: {:error, :invalid_idempotency_key}

  @doc false
  def provision_empty(actor, key, attrs, owner_details) do
    Access.run_operator(actor, fn ->
      changeset =
        Organization.changeset(%Organization{created_by_id: actor, creation_key: key}, attrs)

      with {:ok, draft} <- apply_action(changeset, :insert),
           {:ok, host} <- SiteAddresses.subdomain_host(draft.slug) do
        hash = fingerprint({:owner_setup, draft.mode, draft.name, draft.slug, owner_details})
        changeset = put_change(changeset, :creation_fingerprint, hash)
        SiteAddresses.lock_creation_hosts(draft.slug, host)

        case Repo.insert(changeset, on_conflict: :nothing) do
          {:ok, %{id: nil}} -> replay_creation(actor, key, hash, nil, changeset)
          {:ok, org} -> finish_creation(org, actor, nil, host)
          error -> error
        end
      end
    end)
  end

  defp replay_creation(actor, key, fingerprint, previous, changeset) do
    case Repo.get_by(Organization, created_by_id: actor, creation_key: key) do
      %Organization{creation_fingerprint: ^fingerprint} = organization ->
        {:ok, organization}

      %Organization{creation_fingerprint: ^previous} = organization when is_binary(previous) ->
        if SiteAddresses.permanent(organization.id),
          do: {:error, :idempotency_conflict},
          else: {:ok, organization}

      nil ->
        {:error,
         %{
           add_error(changeset, :slug, "has already been taken", constraint: :unique)
           | action: :insert
         }}

      _ ->
        {:error, :idempotency_conflict}
    end
  end

  defp finish_creation(organization, actor, branch, host) do
    with :ok <- SiteAddresses.reserve_legacy_slug(organization.slug),
         {:ok, _} <- SiteAddresses.reserve_permanent(actor, organization.id, host),
         {:ok, %{rows: [[1]]}} <-
           Repo.query("SELECT platform.provision_studio($1)", [organization.id]),
         :ok <- insert_initial_branch(organization, branch),
         {:ok, _} <- Audit.record(actor, organization.id, "organization.created", organization.id) do
      {:ok, organization}
    end
  end

  defp insert_initial_branch(_, nil), do: :ok

  defp insert_initial_branch(org, {branch, drafts}) do
    with {:ok, _} <-
           OrganizationStorage.run(org.id, fn ->
             with {:ok, created} <- Repo.insert(put_change(branch, :organization_id, org.id)),
                  :ok <- Spaces.put_settings(org.created_by_id, created, drafts, new_branch: true) do
               SiteAddresses.ensure_branch_path(org.id, created.id, created.name)
             end
           end),
         do: :ok
  end
end
