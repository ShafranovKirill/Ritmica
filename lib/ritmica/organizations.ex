defmodule Ritmica.Organizations do
  @moduledoc "Operator onboarding and the organization and branch settings of each business."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Blocks, OrganizationStorage, Repo, SiteAddresses, Spaces}
  alias Ritmica.Identity.Membership
  alias Ritmica.Organizations.{Branch, OnboardingCard, Organization}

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

  def list_for_operator(actor) do
    Access.run_operator(actor, fn ->
      query =
        from(o in Organization,
          order_by: o.id,
          select: map(o, [:id, :name, :slug, :mode, :enabled_blocks, :catalog_public])
        )

      {:ok, Repo.all(query)}
    end)
  end

  def operator_registry(actor, organization_id \\ nil), do: registry(actor, organization_id, nil)
  def operator_page(actor, term, page), do: registry(actor, nil, {String.trim(term), page})

  defp registry(actor, organization_id, criteria) do
    Access.run_operator(actor, fn ->
      branches =
        from(b in Branch, where: b.default, select: %{org: b.organization_id, name: b.name})

      query =
        from(o in Organization,
          as: :organization,
          join: route in "organization_routes",
          prefix: "platform",
          on: route.organization_id == o.id,
          left_join: b in subquery(branches),
          on: b.org == o.id,
          left_join: p in Ritmica.Publication.Page,
          on: p.organization_id == o.id and p.id == o.primary_form_id,
          left_join: v in Ritmica.Publication.Version,
          on: v.id == p.version_id,
          order_by: [asc: o.name, asc: o.id],
          select: %{
            id: o.id,
            name: o.name,
            mode: o.mode,
            storage: route.source,
            public?: o.catalog_public,
            branch: b.name,
            owner_access:
              exists(
                from(m in Membership,
                  where:
                    m.organization_id == parent_as(:organization).id and m.role == :owner and
                      is_nil(m.revoked_at)
                )
              ),
            published_url: fragment("CASE WHEN ? THEN ? END", o.catalog_public, v.release_url),
            online: :online_booking in o.enabled_blocks
          }
        )

      query = if organization_id, do: where(query, [o], o.id == ^organization_id), else: query

      case criteria do
        nil ->
          {:ok, Enum.map(Repo.all(query), &registry_row/1)}

        {term, page} ->
          query = where(query, [o], fragment("strpos(lower(?), lower(?)) > 0", o.name, ^term))
          result = Ritmica.ListPage.read(query, page)
          {:ok, %{result | rows: Enum.map(result.rows, &registry_row/1)}}
      end
    end)
  end

  defp registry_row(%{storage: "studio", id: org, public?: public?} = row) do
    details =
      OrganizationStorage.run(org, fn ->
        branch =
          Repo.one(
            from(b in Branch,
              where: b.organization_id == ^org and b.default,
              select: b.name
            )
          )

        published_url =
          with true <- public?,
               {:ok, _, version} <- Ritmica.Publication.PublishedForm.active(org, :primary),
               do: version.release_url,
               else: (_ -> nil)

        {:ok, %{branch: branch, published_url: published_url}}
      end)

    details =
      case details do
        {:ok, values} -> values
        _ -> %{branch: nil, published_url: nil}
      end

    row |> Map.merge(details) |> Map.drop([:storage, :public?])
  end

  defp registry_row(row), do: Map.drop(row, [:storage, :public?])

  def get_for_operator(actor, organization_id) when is_integer(organization_id) do
    Access.run_operator(actor, fn ->
      Access.found(Repo.get(Organization, organization_id))
    end)
  end

  def branches_for_operator(actor, organization_id),
    do: operator_branches(actor, organization_id, nil)

  def branch_page(actor, organization_id, page, selected),
    do: operator_branches(actor, organization_id, {page, selected})

  defp operator_branches(actor, organization_id, criteria) do
    Access.run_operator(actor, fn ->
      OrganizationStorage.for_organization(organization_id, fn context ->
        query =
          from(b in Branch,
            where: b.organization_id == ^organization_id,
            order_by: [desc: b.default, asc: b.name, asc: b.id],
            select: map(b, [:id, :name, :address, :time_zone, :phone, :default])
          )

        opts = [prefix: OrganizationStorage.prefix(context)]

        case criteria do
          nil ->
            {:ok, Repo.all(query, opts)}

          {page, id} ->
            result = Ritmica.ListPage.read(query, page, opts)
            selected = if id, do: Repo.get(query, id, opts)
            {:ok, Map.put(result, :selected, selected)}
        end
      end)
    end)
  end

  def list_for_account(actor) when is_integer(actor) do
    case Ritmica.Workplace.operator_visit(actor) do
      %{organization_id: id} ->
        org = Repo.get!(Organization, id)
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
        join: o in Organization,
        on: o.id == m.organization_id,
        left_join: profile in Ritmica.Organizations.OwnerSetup,
        on: profile.organization_id == o.id,
        join: account in Ritmica.Identity.Account,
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
      org = Repo.get!(Organization, organization_id)

      with {:ok, org} <- org |> name_changeset(attrs) |> Repo.update(),
           {:ok, _} <- Audit.record(actor, organization_id, "organization.updated", org.id) do
        {:ok, org}
      end
    end)
  end

  def name_changeset(org, attrs) do
    org
    |> cast(attrs, [:name])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required(:name)
    |> validate_length(:name, max: 160)
  end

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
      query = from(b in Access.branches(membership), order_by: [desc: b.default, asc: b.id])
      opts = [prefix: OrganizationStorage.prefix(context)]
      branches = Repo.all(query, opts)
      counts = Spaces.active_counts(organization_id, Enum.map(branches, & &1.id), opts)
      {:ok, Enum.map(branches, &%{&1 | active_space_count: Map.get(counts, &1.id, 0)})}
    end

    if block,
      do: OrganizationStorage.for_account_in_block(actor, organization_id, action, block, read),
      else: OrganizationStorage.for_account(actor, organization_id, action, read)
  end

  def workplace_branches(actor) do
    with {:ok, organizations} <- list_for_account(actor) do
      for org <- Enum.sort_by(organizations, & &1.id),
          {:ok, branches} <- [list_branches(actor, org.id)],
          branch <- branches,
          do: Map.take(branch, [:id, :name, :organization_id])
    end
  end

  def get_branch(actor, organization_id, branch_id, action \\ :member)
      when action in [:member, :branch_settings] do
    OrganizationStorage.for_account(actor, organization_id, action, fn context, membership ->
      branch_profile(membership, branch_id)
      |> Repo.one(prefix: OrganizationStorage.prefix(context))
      |> Access.found()
    end)
  end

  def create_branch(actor, organization_id, attrs) do
    OrganizationStorage.for_account(actor, organization_id, :manage_branches, fn context, _ ->
      Repo.with_organization(context, fn -> insert_branch(actor, organization_id, attrs) end)
    end)
  end

  def create_branch_for_operator(actor, organization_id, attrs) do
    Access.run_operator(actor, fn ->
      OrganizationStorage.for_organization(organization_id, fn context ->
        with {:ok, _} <- lock(organization_id),
             do:
               Repo.with_organization(context, fn ->
                 insert_branch(actor, organization_id, attrs)
               end)
      end)
    end)
  end

  defp insert_branch(actor, organization_id, attrs) do
    with {:ok, organization} <- lock(organization_id),
         {:ok, key} <- branch_creation_key(attrs) do
      hash = if key, do: fingerprint(Map.drop(attrs, [:creation_key, "creation_key"]))

      case branch_with_creation_key(organization_id, key) do
        %Branch{spaces_creation_fingerprint: ^hash} = branch -> {:ok, branch}
        %Branch{} -> {:error, :idempotency_conflict}
        nil -> create_branch_record(actor, organization, attrs, key, hash)
      end
    end
  end

  defp create_branch_record(actor, organization, attrs, key, hash) do
    org = organization.id
    first? = not Repo.exists?(from(b in Branch, where: b.organization_id == ^org))

    with :ok <- branch_setup_allowed(organization, first?),
         {:ok, branch} <-
           Repo.insert(
             %Branch{organization_id: org, default: first?}
             |> Branch.changeset(attrs)
             |> require_branch_address(organization)
             |> put_change(:spaces_creation_key, key)
             |> put_change(:spaces_creation_fingerprint, hash)
           ),
         :ok <- Ritmica.Catalog.Shared.inherit_branch(branch),
         :ok <- Spaces.put_settings(actor, branch, space_drafts(attrs), new_branch: true),
         {:ok, _} <- SiteAddresses.ensure_branch_path(org, branch.id, branch.name),
         {:ok, _} <- Audit.record(actor, org, "branch.created", branch.id) do
      {:ok, branch}
    end
  end

  defp branch_with_creation_key(_, nil), do: nil

  defp branch_with_creation_key(org, key) do
    Repo.one(
      from(b in Branch,
        where: b.organization_id == ^org and b.spaces_creation_key == ^key,
        select_merge: %{spaces_creation_fingerprint: b.spaces_creation_fingerprint}
      )
    )
  end

  defp branch_creation_key(attrs) do
    case attrs[:creation_key] || attrs["creation_key"] do
      nil ->
        {:ok, nil}

      "" ->
        {:ok, nil}

      key when is_binary(key) and byte_size(key) <= 120 ->
        if String.contains?(key, <<0>>), do: {:error, :invalid_idempotency_key}, else: {:ok, key}

      _ ->
        {:error, :invalid_idempotency_key}
    end
  end

  defp space_drafts(attrs), do: Map.get(attrs, :spaces, Map.get(attrs, "spaces"))

  defp require_branch_address(changeset, %{mode: :pro, id: org}) do
    if Ritmica.Organizations.OwnerSetup.managed?(org),
      do: Ecto.Changeset.validate_required(changeset, :address),
      else: changeset
  end

  defp require_branch_address(changeset, _), do: changeset

  defp branch_setup_allowed(org, first?) do
    case Repo.get(Ritmica.Organizations.OwnerSetup, org.id, prefix: "public") do
      %{setup_step: :profile} ->
        {:error, :setup_incomplete}

      %{setup_step: :complete} when org.mode == :master and not first? ->
        {:error, :mode_restricted}

      _ ->
        :ok
    end
  end

  def update_branch(actor, organization_id, branch_id, attrs) do
    OrganizationStorage.for_account(actor, organization_id, :branch_settings, fn context,
                                                                                 membership ->
      prefix = OrganizationStorage.prefix(context)

      query =
        from(b in branch_profile(membership, branch_id),
          lock: fragment("FOR NO KEY UPDATE OF ?", b)
        )

      with {:ok, branch} <- Access.found(Repo.one(query, prefix: prefix)),
           changeset =
             Branch.changeset(branch, attrs)
             |> require_branch_address(Repo.get!(Organization, organization_id, prefix: "public")),
           {:ok, branch} <- Repo.update(changeset),
           :ok <-
             Repo.with_organization(context, fn ->
               Spaces.put_settings(actor, branch, space_drafts(attrs))
             end),
           :ok <- update_profile_path(actor, branch, attrs, prefix),
           :ok <- invalidate_branch_zone(changeset, branch),
           {:ok, _} <-
             Audit.record(actor, organization_id, "branch.updated", branch.id, nil, nil,
               prefix: prefix
             ) do
        {:ok, branch}
      end
    end)
  end

  defp update_profile_path(actor, branch, %{"path" => path} = attrs, prefix) do
    with {:ok, _} <-
           SiteAddresses.update_branch_path(
             branch.organization_id,
             branch.id,
             path,
             Map.get(attrs, "previous_path", :any)
           ),
         {:ok, _} <-
           Audit.record(
             actor,
             branch.organization_id,
             "branch.public_path_updated",
             branch.id,
             nil,
             nil,
             prefix: prefix
           ),
         do: :ok
  end

  defp update_profile_path(_, _, _, _), do: :ok

  defp branch_profile(membership, branch_id) when is_integer(branch_id) do
    from(b in Access.branches(membership),
      where: b.id == ^branch_id,
      select_merge: %{
        booking_visible:
          fragment("coalesce((to_jsonb(?) ->> 'booking_visible')::boolean,true)", b),
        media: fragment("coalesce(to_jsonb(?) -> 'media','[]'::jsonb)", b),
        landmarks: fragment("to_jsonb(?) ->> 'landmarks'", b),
        directions: fragment("to_jsonb(?) ->> 'directions'", b),
        map_url: fragment("to_jsonb(?) ->> 'map_url'", b),
        logo_data: b.logo_data,
        description: b.description,
        opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)
      }
    )
  end

  defp branch_profile(membership, _), do: from(b in Access.branches(membership), where: false)

  defp invalidate_branch_zone(changeset, branch) do
    if Ecto.Changeset.changed?(changeset, :time_zone),
      do: Ritmica.Scheduling.Projection.invalidate_branch(branch),
      else: :ok
  end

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
             Enum.find(Organization.block_keys(), &(to_string(&1) == key)) do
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
            payments: pending_ids(Ritmica.Payments.Attempt, org),
            refunds: pending_ids(Ritmica.Payments.Refund, org),
            receipts: pending_ids(Ritmica.Payments.Receipt, org)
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
  def lock(organization_id) when is_integer(organization_id),
    do: Access.found(Blocks.lock_organization(organization_id, "FOR NO KEY UPDATE"))

  def lock(_), do: {:error, :not_found}

  def fingerprint(fields),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(fields, [:deterministic]))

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
          save_publication(actor, Repo.get!(Organization, org), public?)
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
