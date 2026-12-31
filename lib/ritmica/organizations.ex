defmodule Ritmica.Organizations do
  @moduledoc "Operator onboarding and the organization and branch settings of each business."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, OrganizationStorage, Repo, Spaces}
  alias Ritmica.Organizations.SetupSources
  alias Ritmica.Organizations.SetupSources.Membership
  alias Ritmica.Organizations.{Directory, OnboardingCard, Settings}

  defdelegate booking_location(org, id, lock?), to: Directory
  defdelegate public_map_preview(org, branch, point), to: Directory

  def set_booking_visibility(actor, member, id, visible) when is_boolean(visible) do
    with :owner <- member.role,
         {:ok, _} <- Access.branch(member, id),
         :ok <- Directory.set_booking_visibility(member.organization_id, id, visible),
         {:ok, _} <- Audit.record(actor, member.organization_id, "branch.updated", id) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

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
    with {:ok, rows} <- account_companies(actor),
         :ok <-
           Ritmica.RelationRead.references(
             Ritmica.Setup.RelationDirectory,
             {:setup, :account_companies},
             {:account, actor},
             :company,
             rows
           ) do
      {:ok, rows}
    end
  end

  defp account_companies(actor) do
    case Ritmica.Workplace.operator_visit(actor) do
      %{organization_id: id} ->
        org = Directory.booking_company!(id)
        membership = Access.visit_membership(actor, id)
        profile = Repo.get(Ritmica.Organizations.OwnerSetup, id)

        {:ok,
         [
           Map.merge(
             Map.take(org, [
               :id,
               :name,
               :booking_english,
               :translations,
               :slug,
               :mode,
               :role_policies,
               :enabled_blocks
             ])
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
          booking_english: o.booking_english,
          translations: o.translations,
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

  defdelegate set_booking_english(actor, org, enabled), to: Settings
  defdelegate update_name(actor, organization_id, attrs), to: Settings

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

  def journal_scope?(actor, org, branch) do
    Access.read_journal(actor, org.id, fn member, company ->
      with {:ok, current} <- Directory.schedule_branch(member, org.id, branch.id, :read, []) do
        {:ok, same_scope?(member, company, current, org, branch.time_zone)}
      end
    end) == {:ok, true}
  end

  def journal_card(actor, org, id, details) when is_integer(id) and is_boolean(details) do
    Access.read_journal(actor, org, fn member, company ->
      Ritmica.Scheduling.journal_card(member, company.enabled_blocks, id, details)
    end)
  end

  @doc "Journal and sidebar data share a single, freshly authorized read."
  def journal_period(actor, org, branch_id, day, view, request) do
    Access.read_journal(actor, org, fn member, company ->
      with {:ok, branch} <-
             Directory.schedule_branch(member, org, branch_id, :read, journal: true),
           :ok <- check_refresh(request[:occupancy], member, company, branch),
           today = DateTime.to_date(DateTime.now!(branch.time_zone)),
           {:ok, period} <-
             Ritmica.Scheduling.journal_period(
               member,
               company.enabled_blocks,
               branch,
               day || today,
               view,
               request
             ) do
        if request[:occupancy] do
          {:ok, Map.merge(period, %{branch: branch, today: today})}
        else
          active_count = Enum.count(period.space_state.spaces, &is_nil(&1.archived_at))
          branch = %{branch | active_space_count: active_count}
          branches = member_branches(member, [], %{branch.id => active_count})
          panel = Ritmica.BranchPanel.journal_preferences(member, branch.id)

          setup =
            if branch.schedule_mode,
              do:
                Ritmica.Organizations.OwnerSetup.journal_action(
                  member,
                  company,
                  period.catalog_ready
                )

          {:ok,
           Map.merge(period, %{
             branches: branches,
             branch: branch,
             today: today,
             panel: panel,
             operator_visit: is_nil(member.id),
             setup: setup
           })}
        end
      else
        {:error, :not_found} -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp check_refresh(nil, _, _, _), do: :ok

  defp check_refresh({org, zone}, member, company, branch) do
    if member.role == :owner && member.id && same_scope?(member, company, branch, org, zone),
      do: :ok,
      else: {:error, :changed}
  end

  defp same_scope?(member, company, branch, org, zone) do
    fields = [
      :role,
      :role_profile,
      :custom_role,
      :role_policies,
      :all_branches,
      :view_contacts,
      :refund_payments
    ]

    branch.time_zone == zone &&
      company.enabled_blocks == org.enabled_blocks && company.mode == org.mode &&
      Map.take(org, fields) == Map.take(member, fields)
  end

  defp member_branches(member, opts, known \\ %{}) do
    query =
      from(b in Directory.scoped_branches(member),
        order_by: [desc: b.default, asc: b.id],
        select_merge: %{opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)}
      )

    with_counts(query, member.organization_id, opts, known)
  end

  defp with_counts(query, organization_id, opts, known \\ %{}) do
    branches = Repo.all(query, opts)
    missing = for b <- branches, not Map.has_key?(known, b.id), do: b.id

    counts =
      if missing == [],
        do: known,
        else: Map.merge(known, Spaces.active_counts(organization_id, missing, opts))

    Enum.map(branches, &%{&1 | active_space_count: Map.get(counts, &1.id, 0)})
  end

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
      opts = [prefix: OrganizationStorage.prefix(context)]

      rows =
        if action == :member do
          member_branches(membership, opts)
        else
          query =
            from(b in Directory.scoped_branches(membership),
              order_by: [desc: b.default, asc: b.id]
            )

          with_counts(query, organization_id, opts)
        end

      with :ok <-
             Ritmica.RelationRead.references(
               Ritmica.Setup.RelationDirectory,
               {:setup, :member_locations},
               {:account, actor},
               :location,
               rows
             ),
           do: {:ok, rows}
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

  defdelegate put_onboarding_card(actor, organization_id, attrs), to: Settings

  def get_onboarding_card(actor, organization_id) when is_integer(organization_id) do
    Access.run_operator(actor, fn -> Access.found(Repo.get(OnboardingCard, organization_id)) end)
  end

  defdelegate set_blocks(actor, org, blocks), to: Settings
  defdelegate set_blocks(actor, org, blocks, expected), to: Settings
  defdelegate preview_blocks(actor, org, blocks), to: Settings
  defdelegate toggle_block(actor, org, key, enabled), to: Settings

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
