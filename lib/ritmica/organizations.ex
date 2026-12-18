defmodule Ritmica.Organizations do
  @moduledoc "Operator onboarding and the organization and branch settings of each business."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, OrganizationStorage, Repo, Spaces}
  alias Ritmica.Organizations.SetupSources
  alias Ritmica.Organizations.SetupSources.Membership
  alias Ritmica.Organizations.{Directory, OnboardingCard}

  def validate_branch(nil, attrs), do: Directory.new_branch(attrs, %{})
  def validate_branch(branch, attrs), do: Directory.change_branch(branch, attrs)

  defdelegate create(actor, key, attrs, first_branch), to: Ritmica.Organizations.Creation

  defdelegate provision_empty(actor, key, attrs, owner_details),
    to: Ritmica.Organizations.Creation

  defdelegate list_for_operator(actor), to: Ritmica.Organizations.Registry
  defdelegate operator_registry(actor, organization_id \\ nil), to: Ritmica.Organizations.Registry
  defdelegate operator_page(actor, term, page), to: Ritmica.Organizations.Registry
  defdelegate get_for_operator(actor, organization_id), to: Ritmica.Organizations.Registry
  defdelegate branches_for_operator(actor, organization_id), to: Ritmica.Organizations.Registry

  defdelegate branch_page(actor, organization_id, page, selected),
    to: Ritmica.Organizations.Registry

  def list_for_account(actor) when is_integer(actor) do
    case Ritmica.Workplace.operator_visit(actor) do
      %{organization_id: id} ->
        org = Directory.company!(id)
        membership = Access.visit_membership(actor, id)
        profile = Repo.get(Ritmica.Organizations.OwnerSetup, id)

        {:ok,
         [
           Map.merge(
             Map.take(org, [:id, :name, :slug, :mode, :role_policies, :enabled_blocks])
             |> Map.put(:managed_schedule, profile != nil and not is_nil(profile.setup_owner_id))
             |> Map.put(:policy_admin, true),
             Map.take(membership, [
               :role,
               :role_profile,
               :custom_role,
               :all_branches,
               :view_contacts,
               :refund_payments,
               :manage_notifications
             ])
           )
         ]}

      nil ->
        staff_organizations(actor)
    end
  end

  defp staff_organizations(actor) do
    query =
      from(m in Membership,
        join: o in subquery(Directory.company_directory()),
        on: o.id == m.organization_id,
        left_join: profile in Ritmica.Organizations.OwnerSetup,
        on: profile.organization_id == o.id,
        join: account in SetupSources.Account,
        on: account.id == m.account_id,
        where: m.account_id == ^actor and is_nil(m.revoked_at),
        order_by: o.id,
        select: %{
          id: o.id,
          name: o.name,
          slug: o.slug,
          policy_admin: account.operator,
          setup_pending:
            profile.setup_owner_id == m.account_id and profile.setup_step == :profile,
          managed_schedule: not is_nil(profile.setup_owner_id),
          owner_setup: not is_nil(profile.setup_step),
          mode: o.mode,
          role: m.role,
          role_profile: m.role_profile,
          custom_role: m.custom_role,
          all_branches: m.all_branches,
          role_policies: o.role_policies,
          view_contacts: m.view_contacts,
          refund_payments: m.refund_payments,
          manage_notifications: m.manage_notifications,
          enabled_blocks: o.enabled_blocks
        }
      )

    {:ok, Enum.map(Repo.all(query), &Ritmica.Permissions.apply_flags(&1, &1.role_policies))}
  end

  def update_name(actor, organization_id, attrs) do
    Access.run_locked(actor, organization_id, :edit_organization, "FOR NO KEY UPDATE", fn _ ->
      org = Directory.company!(organization_id)

      with {:ok, org} <- org |> name_changeset(attrs) |> Repo.update(),
           {:ok, _} <- Audit.record(actor, organization_id, "organization.updated", org.id) do
        {:ok, org}
      end
    end)
  end

  defdelegate name_changeset(org, attrs), to: Ritmica.Organizations.Rename

  def operator_contact_changeset(org, card, attrs) do
    changeset = OnboardingCard.changeset(card || %OnboardingCard{organization_id: org.id}, attrs)

    invalid_type? =
      Enum.any?(changeset.errors, fn {_, {_, opts}} -> opts[:validation] == :cast end)

    if card || changeset.changes != %{} || invalid_type?, do: changeset
  end

  def update_operator_profile(actor, organization_id, attrs, revision, card_revision) do
    Access.run_operator(actor, fn ->
      with {:ok, org} <- lock(organization_id),
           :ok <- Repo.check_revision(org, revision),
           card = Repo.get(OnboardingCard, org.id),
           :ok <- Repo.check_revision(card, card_revision),
           {:ok, updated} <- org |> name_changeset(attrs) |> Repo.update(),
           :ok <- sync_operator_profile_name(updated),
           {:ok, _} <- save_operator_contacts(operator_contact_changeset(org, card, attrs)),
           {:ok, _} <- Audit.record(actor, org.id, "organization.profile_updated", org.id) do
        {:ok, updated}
      end
    end)
  end

  defp sync_operator_profile_name(org) do
    from(p in Ritmica.Organizations.OwnerSetup,
      where: p.organization_id == ^org.id and p.name != ^org.name
    )
    |> Repo.update_all(set: [name: org.name], inc: [setup_revision: 1])

    :ok
  end

  defp save_operator_contacts(nil), do: {:ok, nil}
  defp save_operator_contacts(changeset), do: Repo.insert_or_update(changeset)

  def list_branches(actor, organization_id, action \\ :member)
      when action in [
             :member,
             :manage_branches,
             :network_records,
             :network_customers,
             :network_reports,
             :network_catalog,
             :shared_promotions,
             :shared_benefits
           ] do
    block =
      %{
        network_reports: :reports_and_payroll,
        shared_promotions: :crm,
        shared_benefits: :passes_and_gift_cards
      }[action]

    read = fn context, membership ->
      query =
        from(b in Directory.scoped_branches(membership), order_by: [desc: b.default, asc: b.id])

      opts = [prefix: OrganizationStorage.prefix(context)]
      branches = Repo.all(query, opts)
      counts = Spaces.active_counts(organization_id, Enum.map(branches, & &1.id), opts)
      {:ok, Enum.map(branches, &%{&1 | active_space_count: Map.get(counts, &1.id, 0)})}
    end

    if block,
      do: Ritmica.Access.for_account_in_block(actor, organization_id, action, block, read),
      else: Ritmica.Access.for_account(actor, organization_id, action, read)
  end

  def workplace_branches(actor) do
    with {:ok, organizations} <- list_for_account(actor) do
      for org <- Enum.sort_by(organizations, & &1.id),
          {:ok, branches} <- [list_branches(actor, org.id)],
          branch <- branches,
          do: Map.take(branch, [:id, :name, :organization_id])
    end
  end

  defdelegate get_branch(actor, organization_id, branch_id, action \\ :member),
    to: Ritmica.Organizations.BranchSetup

  defdelegate create_branch(actor, organization_id, attrs), to: Ritmica.Organizations.BranchSetup

  defdelegate create_branch_for_operator(actor, organization_id, attrs),
    to: Ritmica.Organizations.BranchSetup

  defdelegate update_branch(actor, organization_id, branch_id, attrs),
    to: Ritmica.Organizations.BranchSetup

  def put_onboarding_card(actor, organization_id, attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, _} <- lock(organization_id),
           card =
             Repo.get(OnboardingCard, organization_id) ||
               %OnboardingCard{organization_id: organization_id},
           {:ok, card} <- card |> OnboardingCard.changeset(attrs) |> Repo.insert_or_update(),
           {:ok, _} <- Audit.record(actor, organization_id, "onboarding.updated", organization_id) do
        {:ok, card}
      end
    end)
  end

  def get_onboarding_card(actor, organization_id) when is_integer(organization_id) do
    Access.run_operator(actor, fn -> Access.found(Repo.get(OnboardingCard, organization_id)) end)
  end

  def set_blocks(actor, organization_id, blocks) when is_list(blocks) do
    change_blocks(actor, organization_id, fn ->
      with {:ok, organization} <- lock(organization_id),
           do: persist_blocks(actor, organization, blocks)
    end)
  end

  defp persist_blocks(actor, organization, blocks) do
    with {:ok, updated} <- save_blocks(organization, blocks),
         {:ok, _} <-
           Audit.record(actor, organization.id, "organization.blocks_updated", organization.id) do
      {:ok, {:updated, updated, organization.enabled_blocks -- updated.enabled_blocks}}
    end
  end

  defp change_blocks(actor, org, callback) do
    case with_block_scope(actor, org, callback) do
      {:ok, {:updated, updated, disabled}} ->
        if disabled != [] do
          Phoenix.PubSub.broadcast(
            Ritmica.PubSub,
            Ritmica.Workplace.blocks_topic(org),
            :workplace_access_changed
          )
        end

        {:ok, updated}

      result ->
        result
    end
  end

  def toggle_block(actor, org, key, enabled) when is_boolean(enabled) do
    change_blocks(actor, org, fn ->
      with {:ok, organization} <- lock(org),
           block when not is_nil(block) <-
             Enum.find(Directory.block_keys(), &(to_string(&1) == key)) do
        current = organization.enabled_blocks
        selected = if enabled, do: Enum.uniq([block | current]), else: List.delete(current, block)

        with {:ok, plan} <- block_plan(organization, selected) do
          cond do
            plan.enabled == [] and plan.disabled == [] ->
              {:ok, organization}

            plan.disabled != [] ->
              {:ok, {:confirm, Map.put(plan, :selected, selected)}}

            true ->
              persist_blocks(actor, organization, selected)
          end
        end
      else
        nil -> {:error, :invalid_block}
        error -> error
      end
    end)
  end

  def preview_blocks(actor, organization_id, blocks) when is_list(blocks) do
    with_block_scope(actor, organization_id, fn ->
      with {:ok, organization} <- lock(organization_id), do: block_plan(organization, blocks)
    end)
  end

  def set_blocks(actor, organization_id, blocks, expected)
      when is_list(blocks) and is_binary(expected) do
    change_blocks(actor, organization_id, fn ->
      with {:ok, organization} <- lock(organization_id),
           {:ok, plan} <- block_plan(organization, blocks),
           true <- plan.revision == expected do
        persist_blocks(actor, organization, blocks)
      else
        false -> {:error, :stale_preview}
        error -> error
      end
    end)
  end

  defp with_block_scope(actor, org, callback) do
    Access.run_operator(actor, fn -> OrganizationStorage.run(org, callback) end)
  end

  defp block_plan(organization, requested) do
    changes = cast(organization, %{enabled_blocks: requested}, [:enabled_blocks])

    if changes.valid? do
      current = Enum.sort(organization.enabled_blocks)
      selected = changes |> get_field(:enabled_blocks) |> Enum.uniq() |> Enum.sort()
      disabled = current -- selected
      org = organization.id

      obligations =
        if :payments in disabled or :online_booking in disabled do
          %{
            payments: pending_ids(SetupSources.Attempt, org),
            refunds: pending_ids(SetupSources.Refund, org),
            receipts: pending_ids(SetupSources.Receipt, org)
          }
        else
          %{}
        end

      digest =
        :crypto.hash(
          :sha256,
          :erlang.term_to_binary({org, current, selected, obligations}, [:deterministic])
        )

      {:ok,
       %{
         enabled: selected -- current,
         disabled: disabled,
         open: Map.new(obligations, fn {kind, rows} -> {kind, length(rows)} end),
         revision: Base.url_encode64(digest, padding: false)
       }}
    else
      {:error, changes}
    end
  end

  defp pending_ids(module, org) do
    Repo.all(
      from(r in module,
        where: r.organization_id == ^org and r.status in [:pending, :review],
        order_by: r.id,
        select: {r.id, r.status, r.updated_at}
      )
    )
  end

  def set_catalog_public(actor, organization_id, true) do
    Access.run_operator(actor, fn ->
      # Lock the same row as block changes before checking publication eligibility.
      with {:ok, organization} <- lock(organization_id),
           true <- :online_booking in organization.enabled_blocks do
        save_publication(actor, organization, true)
      else
        false -> {:error, :block_disabled}
        error -> error
      end
    end)
  end

  def set_catalog_public(actor, organization_id, false) do
    Access.run_operator(actor, fn ->
      with {:ok, organization} <- lock(organization_id),
           do: save_publication(actor, organization, false)
    end)
  end

  @doc false
  defdelegate lock(organization_id), to: Directory, as: :lock_company
  defdelegate publication_company(id), to: Directory
  defdelegate set_primary_form(id, form_id), to: Directory

  defdelegate fingerprint(fields), to: Directory

  defp save_blocks(organization, blocks) do
    changeset = cast(organization, %{enabled_blocks: blocks}, [:enabled_blocks])

    case fetch_change(changeset, :enabled_blocks) do
      {:ok, values} ->
        changeset |> put_change(:enabled_blocks, Enum.uniq(values)) |> Repo.update()

      :error ->
        Repo.update(changeset)
    end
  end

  @doc false
  def set_form_visibility(actor, org, public?) do
    if Access.operator(actor) == :ok do
      set_catalog_public(actor, org, public?)
    else
      Access.run_in_block(
        actor,
        org,
        :manage,
        :online_booking,
        fn _ ->
          save_publication(actor, Directory.company!(org), public?)
        end,
        "FOR NO KEY UPDATE"
      )
    end
  end

  defp save_publication(actor, organization, public?) do
    with {:ok, organization} <- organization |> change(catalog_public: public?) |> Repo.update(),
         {:ok, _} <-
           Audit.record(actor, organization.id, "catalog.visibility_updated", organization.id) do
      {:ok, organization}
    end
  end

  defdelegate block_keys(), to: Directory

  def validate_draft(draft, values) do
    Ritmica.Organizations.Onboarding.validate_wizard(
      Map.merge(draft.data, values),
      min(draft.step, 3),
      :next
    )
  end

  def provision_owner(actor, key, params) do
    Ritmica.Organizations.OwnerSetup.provision(actor, key, params, params["password"] || "")
  end

  defdelegate start_onboarding(actor), to: Ritmica.Organizations.Onboarding, as: :start
  defdelegate onboarding(actor, id), to: Ritmica.Organizations.Onboarding, as: :get

  defdelegate save_wizard(actor, id, revision, step, direction, attrs),
    to: Ritmica.Organizations.Onboarding,
    as: :save_wizard

  defdelegate finish_wizard(actor, id, revision, attrs, password),
    to: Ritmica.Organizations.Onboarding,
    as: :finish_wizard

  defdelegate finish_setup(actor, org, revision, attrs),
    to: Ritmica.Organizations.OwnerSetup,
    as: :finish

  defdelegate save_owner_setup(actor, org, revision, attrs),
    to: Ritmica.Organizations.OwnerSetup,
    as: :operator_save

  defdelegate owner_details(actor, org),
    to: Ritmica.Organizations.OwnerSetup,
    as: :operator_details

  defdelegate owner_setup(actor, org), to: Ritmica.Organizations.OwnerSetup, as: :get
  defdelegate setup_progress(actor, org), to: Ritmica.Organizations.OwnerSetup, as: :progress
end
