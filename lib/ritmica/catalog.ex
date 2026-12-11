defmodule Ritmica.Catalog do
  @moduledoc "Business-wide services, branch assignments and performer-specific local prices."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, OrganizationStorage, Repo}
  alias Ritmica.Catalog.{Assignments, BranchSettings, Category, Offering, Performer, Service}
  alias Ritmica.Identity.Membership
  alias Ritmica.Organizations.{Branch, Organization}

  def create_performer(actor, organization_id, attrs) do
    save(actor, organization_id, :performer, fn opts ->
      %Performer{organization_id: organization_id}
      |> Performer.changeset(attrs)
      |> Repo.insert(opts)
    end)
  end

  def update_performer(actor, organization_id, performer_id, attrs, expected \\ :any) do
    save(actor, organization_id, :performer, fn opts ->
      with {:ok, performer} <- lock_record(Performer, organization_id, performer_id, opts),
           :ok <- active_performer(performer),
           :ok <- Repo.check_revision(performer, expected) do
        performer |> Performer.changeset(attrs) |> Repo.update()
      end
    end)
  end

  def link_performer_account(actor, organization_id, performer_id, account_id) do
    save(actor, organization_id, :performer, fn opts ->
      with {:ok, performer} <- lock_record(Performer, organization_id, performer_id, opts),
           :ok <- active_performer(performer),
           {:ok, _} <- Access.authorize(account_id, organization_id, :member) do
        performer
        |> change(account_id: account_id)
        |> unique_constraint([:organization_id, :account_id])
        |> Repo.update()
      end
    end)
  end

  defp active_performer(%Performer{dismissed_at: nil}), do: :ok
  defp active_performer(_), do: {:error, :not_found}

  defdelegate assign_performer(actor, organization_id, branch_id, performer_id), to: Assignments

  def create_category(actor, organization_id, attrs) do
    save(actor, organization_id, :category, fn opts ->
      %Category{organization_id: organization_id}
      |> Category.changeset(attrs)
      |> Repo.insert(opts)
    end)
  end

  def update_category(actor, organization_id, category_id, attrs, expected \\ :any) do
    save(actor, organization_id, :category, fn opts ->
      with {:ok, category} <- lock_record(Category, organization_id, category_id, opts),
           :ok <- network_owned(category),
           :ok <- Repo.check_revision(category, expected) do
        category |> Category.changeset(attrs) |> Repo.update()
      end
    end)
  end

  def delete_category(actor, org, branch, id, revision)
      when is_integer(id) and is_binary(revision) do
    permission = if is_nil(branch), do: :network_catalog, else: :edit_branch

    Access.run_locked(actor, org, permission, "FOR NO KEY UPDATE", fn member ->
      with :ok <- category_delete_scope(member, branch),
           {:ok, category} <- lock_record(Category, org, id),
           true <- category.owner_branch_id == branch,
           :ok <- Repo.check_revision(category, revision),
           {:ok, deleted} <- delete_unused_category(category),
           {:ok, _} <- Audit.record(actor, org, "category.deleted", id, branch) do
        {:ok, deleted}
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def delete_category(_, _, _, _, _), do: {:error, :not_found}

  defp category_delete_scope(_member, nil), do: :ok

  defp category_delete_scope(member, branch) do
    with {:ok, _} <- Access.branch(member, branch), do: :ok
  end

  @doc false
  def delete_unused_category(%Category{id: id, organization_id: org} = category) do
    opts = [prefix: Ecto.get_meta(category, :prefix)]

    query =
      from(p in "publications",
        left_join: v in "publication_versions",
        on: v.id == p.version_id,
        where:
          p.organization_id == ^org and
            (fragment(
               "jsonb_path_exists(?, '$.**.category_ids[*] \\? (@ == $id)', jsonb_build_object('id', ?::bigint))",
               p.draft,
               ^id
             ) or
               fragment(
                 "jsonb_path_exists(?, '$.**.category_ids[*] \\? (@ == $id)', jsonb_build_object('id', ?::bigint))",
                 v.content,
                 ^id
               ))
      )

    Repo.one!(from(c in Category, where: c.id == ^id, select: c.id, lock: "FOR UPDATE"), opts)

    cond do
      Repo.exists?(
        from(s in Service, where: s.category_id == ^id and s.organization_id == ^org),
        opts
      ) ->
        {:error, :category_in_use}

      Repo.exists?(query, opts) ->
        {:error, :category_in_form}

      true ->
        category
        |> change()
        |> foreign_key_constraint(:id, name: :services_category_id_fkey)
        |> Repo.delete()
        |> case do
          {:error, %Ecto.Changeset{}} -> {:error, :category_in_use}
          result -> result
        end
    end
  end

  def save_network_category(actor, org, item, attrs, targets, revision) do
    Access.run_locked(actor, org, :network_catalog, "FOR NO KEY UPDATE", fn member ->
      with {:ok, ids} <- Ritmica.Catalog.BranchScope.targets(member, nil, targets),
           {:ok, category} <-
             if(item,
               do: update_category(actor, org, item.id, attrs, revision),
               else: create_category(actor, org, attrs)
             ),
           :ok <- category_assignments_fit(org, category.id, ids) do
        Repo.update(change(category, branch_ids: ids))
      end
    end)
  end

  defp category_assignments_fit(_, _, []), do: :ok

  defp category_assignments_fit(org, category, ids) do
    outside =
      from(s in Service,
        join: a in "service_branches",
        on: a.service_id == s.id,
        where:
          s.organization_id == ^org and s.category_id == ^category and a.active and
            a.branch_id not in ^ids
      )

    if Repo.exists?(outside), do: {:error, :invalid_selection}, else: :ok
  end

  def list_categories(actor, organization_id) do
    Access.run(actor, organization_id, :network_catalog, fn _ ->
      {:ok, Repo.all(ordered_categories(organization_id))}
    end)
  end

  defp network_owned(%{owner_branch_id: nil}), do: :ok
  defp network_owned(_), do: {:error, :not_found}

  defdelegate move_branch_category(actor, org, branch, source, target), to: BranchSettings
  defdelegate set_branch_visibility(actor, org, branch, kind, id, visible), to: BranchSettings

  def branch_categories(actor, org, branch, opts \\ []) do
    permission = if opts[:include_hidden], do: :edit_branch, else: :catalog

    Access.run(actor, org, permission, fn member ->
      with {:ok, _} <- Access.branch(member, branch) do
        query = BranchSettings.categories(org, branch)

        query =
          if opts[:include_hidden],
            do: query,
            else: where(query, [category_setting: pref], coalesce(pref.visible, true))

        {:ok, Repo.all(query)}
      end
    end)
  end

  def save_branch_item(actor, org, branch, schema, id, attrs, expected)
      when schema in [Category, Service] do
    Access.run(actor, org, :edit_branch, fn member ->
      with {:ok, _} <- Assignments.lock_branch(member, branch),
           {:ok, record} <- branch_item(schema, org, branch, id),
           :ok <- Repo.check_revision(if(id, do: record), expected),
           changeset <- schema.changeset(record, attrs),
           :ok <- category_scope(changeset, org, branch),
           {:ok, item} <- Repo.insert_or_update(changeset),
           :ok <- assign_new_service(actor, item, id, branch),
           :ok <- first_owner_performer(member, item, id, branch),
           {:ok, _} <-
             Audit.record(
               actor,
               org,
               "branch_catalog.saved",
               item.id,
               branch,
               if(schema == Category, do: "category", else: "service")
             ) do
        {:ok, item}
      end
    end)
  end

  defp branch_item(schema, org, branch, nil),
    do: {:ok, struct(schema, organization_id: org, owner_branch_id: branch)}

  defp branch_item(schema, org, branch, id) do
    case lock_record(schema, org, id) do
      {:ok, %{owner_branch_id: ^branch}} = result -> result
      _ -> {:error, :not_found}
    end
  end

  defp category_scope(changeset, org, branch, opts \\ [])

  defp category_scope(%{data: %Service{}, valid?: true} = changeset, org, branch, opts) do
    validate_category_scope(get_field(changeset, :category_id), changeset, org, branch, opts)
  end

  defp category_scope(_, _, _, _), do: :ok

  defp validate_category_scope(nil, _, _, _, _), do: :ok

  defp validate_category_scope(category, changeset, org, branch, opts) do
    # Older studio versions are readable while a migration is pending.
    query =
      from(c in Category,
        where: c.id == ^category and c.organization_id == ^org,
        select: %{
          owner_branch_id: c.owner_branch_id,
          branch_ids: c.branch_ids,
          format: fragment("to_jsonb(?) ->> 'format'", c)
        },
        lock: "FOR SHARE"
      )

    type = get_field(changeset, :service_type)

    case Repo.one(query, opts) do
      %{format: format} when not is_nil(format) and format != type ->
        {:error, add_error(changeset, :service_type, "must match the category format")}

      %{owner_branch_id: owner, branch_ids: ids} when is_nil(owner) or owner == branch ->
        if is_nil(branch) or ids == [] or branch in ids,
          do: :ok,
          else: {:error, :invalid_selection}

      _ ->
        {:error, add_error(changeset, :category_id, "is invalid")}
    end
  end

  defp first_owner_performer(
         %{role: :owner, account_id: actor, organization_id: org},
         %Service{},
         nil,
         branch
       ) do
    if Repo.aggregate(from(b in Branch, where: b.organization_id == ^org), :count) == 1 and
         not Repo.exists?(from(p in Performer, where: p.organization_id == ^org)) do
      name = Repo.get!(Ritmica.Identity.Account, actor).name

      with {:ok, performer} <- create_performer(actor, org, %{name: name}),
           {:ok, _} <- link_performer_account(actor, org, performer.id, actor),
           {:ok, _} <- assign_performer(actor, org, branch, performer.id),
           do: :ok
    else
      :ok
    end
  end

  defp first_owner_performer(_, _, _, _), do: :ok

  defp assign_new_service(actor, %Service{} = item, nil, branch),
    do: Assignments.assign_legacy_service(actor, item.organization_id, item.id, branch)

  defp assign_new_service(_, _, _, _), do: :ok

  defp ordered_categories(org) do
    from(c in Category,
      where: c.organization_id == ^org and is_nil(c.owner_branch_id),
      order_by: [asc_nulls_last: c.position, asc: c.id]
    )
  end

  def list_services(actor, organization_id, opts \\ []) do
    Access.run(actor, organization_id, :network_catalog, fn _ ->
      query =
        from(s in Service,
          where: s.organization_id == ^organization_id and is_nil(s.owner_branch_id),
          order_by: s.id
        )

      query =
        if opts[:with_photos],
          do: from(s in query, select_merge: %{photo_data: s.photo_data}),
          else: query

      {:ok, Repo.all(query)}
    end)
  end

  def performer_photo(actor, organization_id, branch_id, performer_id) do
    performer_image(actor, organization_id, branch_id, performer_id, :photo_data)
  end

  def performer_thumbnail(actor, organization_id, branch_id, performer_id) do
    performer_image(actor, organization_id, branch_id, performer_id, :thumbnail_data)
  end

  defp performer_image(actor, organization_id, branch_id, performer_id, field) do
    Access.run(actor, organization_id, :catalog, fn membership ->
      with {:ok, branch} <- Access.branch(membership, branch_id) do
        query =
          from(p in Ritmica.Scheduling.Scope.performers(membership),
            join: assignment in "performer_branches",
            on:
              assignment.organization_id == p.organization_id and assignment.performer_id == p.id,
            where:
              assignment.branch_id == ^branch.id and assignment.active == true and
                p.id == ^performer_id,
            select: {p.id, field(p, ^field)}
          )

        case Repo.one(query) do
          {_, photo} -> {:ok, photo}
          nil -> {:error, :not_found}
        end
      end
    end)
  end

  def performer_profile(actor, org, id) do
    Access.run(actor, org, :manage, fn _ ->
      Access.found(
        Repo.one(
          from(p in Performer,
            where: p.organization_id == ^org and p.id == ^id,
            select_merge: %{photo_data: p.photo_data}
          )
        )
      )
    end)
  end

  def list_performers(actor, organization_id, opts \\ []) do
    Access.run(actor, organization_id, :manage, fn _ ->
      query = from(p in Performer, where: p.organization_id == ^organization_id, order_by: p.id)

      query =
        if opts[:include_dismissed], do: query, else: where(query, [p], is_nil(p.dismissed_at))

      query =
        if opts[:with_photos],
          do: from(p in query, select_merge: %{photo_data: p.photo_data}),
          else: query

      {:ok, Repo.all(query)}
    end)
  end

  def performer_assignments(actor, org), do: Assignments.list(actor, org, :performer)

  def branch_service_definitions(actor, org, branch_id) do
    Access.run(actor, org, :edit_branch, fn member ->
      with {:ok, branch} <- Access.branch(member, branch_id) do
        {:ok,
         Repo.all(
           from(s in Service,
             join: a in "service_branches",
             on: a.service_id == s.id and a.organization_id == s.organization_id,
             where: s.organization_id == ^org and a.branch_id == ^branch.id and a.active == true,
             order_by: [s.name, s.id],
             select_merge: %{photo_data: s.photo_data, branch_visible: a.visible}
           )
         )}
      end
    end)
  end

  def branch_performers(actor, org, branch_id, opts \\ []) do
    Access.run(actor, org, :catalog, fn member ->
      with {:ok, branch} <- Access.branch(member, branch_id) do
        {:ok,
         Repo.all(
           from(p in Ritmica.Scheduling.Scope.performers(member),
             where: is_nil(p.dismissed_at) or ^(opts[:include_dismissed] == true),
             join: a in "performer_branches",
             on: a.performer_id == p.id and a.organization_id == p.organization_id,
             where: a.branch_id == ^branch.id and a.active == true,
             order_by: p.name
           )
         )}
      end
    end)
  end

  def create_service(actor, organization_id, attrs) do
    save(actor, organization_id, :service, fn opts ->
      changeset = Service.changeset(%Service{organization_id: organization_id}, attrs)

      with :ok <- category_scope(changeset, organization_id, nil, opts),
           do: Repo.insert(changeset, opts)
    end)
  end

  def update_service(actor, organization_id, service_id, attrs, expected \\ :any) do
    save(actor, organization_id, :service, fn opts ->
      with {:ok, service} <- lock_record(Service, organization_id, service_id, opts),
           :ok <- network_owned(service),
           :ok <- Repo.check_revision(service, expected) do
        changeset = Service.changeset(service, attrs)

        with :ok <- category_scope(changeset, organization_id, nil, opts),
             do: Repo.update(changeset)
      end
    end)
  end

  def put_offering(actor, org, branch, performer, service, attrs)
      when is_integer(branch) and is_integer(performer) and is_integer(service) do
    OrganizationStorage.for_account(actor, org, :manage, fn context, member ->
      opts = [prefix: OrganizationStorage.prefix(context)]

      offering = %Offering{
        organization_id: org,
        branch_id: branch,
        performer_id: performer,
        service_id: service
      }

      with {:ok, _} <- Assignments.lock_branch(member, branch, opts),
           :ok <- legacy_assignment(actor, offering, opts),
           {:ok, saved} <- upsert_offering(offering, attrs, opts),
           {:ok, _} <- Audit.record(actor, org, "offering.saved", saved.id, branch, nil, opts) do
        {:ok, saved}
      end
    end)
  end

  def save_branch_offering(
        actor,
        org,
        branch,
        performer,
        service,
        attrs,
        expected,
        online_editor?
      ) do
    save_offering(
      actor,
      org,
      branch,
      performer,
      service,
      attrs,
      expected,
      online_editor?,
      :branch
    )
  end

  @doc false
  def save_network_offering(actor, org, branch, performer, service, attrs, expected) do
    save_offering(
      actor,
      org,
      branch,
      performer,
      service,
      attrs,
      expected,
      Map.has_key?(attrs, :public),
      :network
    )
  end

  defp save_offering(
         actor,
         org,
         branch,
         performer,
         service,
         attrs,
         expected,
         online_editor?,
         scope
       ) do
    # The lock order matches booking admission and entitlement changes.
    access = fn member ->
      with {:ok, _} <- Assignments.lock_branch(member, branch),
           {:ok, _} <- branch_item(Service, org, if(scope == :branch, do: branch), service),
           true <- Assignments.assigned?(org, :performer, performer, branch),
           true <- Assignments.assigned?(org, :service, service, branch),
           offering <- %Offering{
             organization_id: org,
             branch_id: branch,
             performer_id: performer,
             service_id: service
           },
           existing <-
             Repo.get_by(
               Offering,
               Map.take(offering, [:organization_id, :branch_id, :performer_id, :service_id])
             ),
           :ok <- Repo.check_revision(existing, expected),
           attrs <- if(online_editor?, do: attrs, else: Map.drop(attrs, [:public, "public"])),
           {:ok, saved} <- save_local_terms(existing, offering, attrs),
           {:ok, _} <- Audit.record(actor, org, "offering.saved", saved.id, branch) do
        {:ok, saved}
      else
        false -> {:error, :not_found}
        error -> error
      end
    end

    permission = if scope == :network, do: :network_catalog, else: :edit_branch

    if online_editor?,
      do: Access.run_in_block(actor, org, permission, :online_booking, access),
      else: Access.run(actor, org, permission, access)
  end

  defp save_local_terms(nil, offering, attrs),
    do: offering |> Offering.changeset(attrs) |> Repo.insert()

  defp save_local_terms(existing, _, attrs),
    do: existing |> Offering.changeset(attrs) |> Repo.update()

  defp legacy_assignment(actor, offering, opts) do
    %{organization_id: org, branch_id: branch, service_id: service, performer_id: performer} =
      offering

    with true <- Assignments.assigned?(org, :performer, performer, branch, opts),
         :ok <- Assignments.assign_legacy_service(actor, org, service, branch, opts) do
      :ok
    else
      false -> {:error, add_error(change(offering), :performer_id, "does not exist")}
      {:error, :not_found} -> {:error, add_error(change(offering), :service_id, "does not exist")}
    end
  end

  defp upsert_offering(offering, attrs, opts) do
    keys = [:organization_id, :branch_id, :performer_id, :service_id]
    fields = [:price_minor, :inherits_price, :currency, :public, :updated_at]

    fields =
      if Map.has_key?(attrs, :duration_minutes) or Map.has_key?(attrs, "duration_minutes"),
        do: [:duration_minutes | fields],
        else: fields

    offering
    |> Offering.changeset(attrs)
    |> Repo.insert(
      Keyword.merge(opts, conflict_target: keys, on_conflict: {:replace, fields}, returning: true)
    )
  end

  def branch_services(actor, org, branch_id) do
    with_branch_offerings(actor, org, branch_id, fn query, opts ->
      ids = from(o in query, select: o.service_id)

      {:ok,
       Repo.all(
         from(s in Service,
           where: s.organization_id == ^org and s.id in subquery(ids),
           order_by: s.name
         ),
         opts
       )}
    end)
  end

  def list_offerings(actor, organization_id, branch_id) do
    with_branch_offerings(actor, organization_id, branch_id, fn query, opts ->
      {:ok, Repo.all(query, opts)}
    end)
  end

  defp with_branch_offerings(actor, organization_id, branch_id, callback) do
    OrganizationStorage.for_account(actor, organization_id, :catalog, fn context, membership ->
      opts = [prefix: OrganizationStorage.prefix(context)]

      with {:ok, branch} <- Access.branch(membership, branch_id, opts) do
        query =
          from(o in Offering,
            as: :offering,
            where: ^Assignments.available(:offering),
            where: o.organization_id == ^organization_id and o.branch_id == ^branch.id,
            order_by: o.id
          )

        callback.(restrict_offerings(query, membership), opts)
      end
    end)
  end

  def public_catalog(slug) when is_binary(slug) do
    slug = Organization.normalize_slug(slug)

    query =
      from(o in Organization,
        where:
          o.slug == ^slug and o.catalog_public and
            fragment("? = ANY(?)", "online_booking", o.enabled_blocks)
      )

    with {:ok, id} <- Access.found(Repo.one(select(query, [o], o.id))) do
      public_catalog_for(id, query)
    end
  end

  @doc false
  def preview_catalog(org),
    do: public_catalog_for(org, from(o in Organization, where: o.id == ^org))

  defp public_catalog_for(org, query) do
    OrganizationStorage.run(org, fn -> public_catalog_query(query) end)
  end

  defp public_catalog_query(organizations) do
    # Resolve visibility and build the public projection in a single database snapshot.
    prefix = Repo.organization_prefix() || "public"

    active_offers =
      from(offer in Offering, as: :offering, where: ^Assignments.available(:offering))
      |> put_query_prefix(prefix)

    query =
      from(o in organizations,
        left_join: offer in subquery(active_offers),
        on: offer.organization_id == o.id and offer.public,
        left_join: service in Service,
        prefix: ^prefix,
        on: service.organization_id == o.id and service.id == offer.service_id,
        left_join: category in Category,
        prefix: ^prefix,
        on: category.organization_id == o.id and category.id == service.category_id,
        left_join: pref in "branch_category_settings",
        prefix: ^prefix,
        on: pref.branch_id == offer.branch_id and pref.category_id == category.id,
        left_join: performer in Performer,
        prefix: ^prefix,
        on: performer.organization_id == o.id and performer.id == offer.performer_id,
        left_join: branch in Branch,
        prefix: ^prefix,
        on: branch.organization_id == o.id and branch.id == offer.branch_id,
        order_by: [
          asc: branch.id,
          asc_nulls_last: pref.position,
          asc_nulls_last: category.position,
          asc: category.id,
          asc: service.id,
          asc: performer.name,
          asc: performer.id
        ],
        select: {
          map(o, [:slug, :name]),
          %{
            branch:
              map(branch, [
                :id,
                :name,
                :time_zone,
                :address,
                :booking_horizon_days,
                :cancellation_notice_minutes
              ]),
            category: map(category, [:id, :name]),
            service:
              map(service, [
                :id,
                :name,
                :public_description,
                :public_name_en,
                :public_name,
                :public_description_html,
                :price_min_minor,
                :price_max_minor,
                :trial_enabled,
                :trial_price_minor,
                :service_type,
                :capacity,
                :pass_required,
                :prepayment_required,
                :duration_minutes,
                :buffer_before_minutes,
                :buffer_after_minutes
              ]),
            performer:
              map(performer, [:id, :name, :public_description, :specialization, :position]),
            duration_minutes: coalesce(offer.duration_minutes, service.duration_minutes),
            performer_visible:
              is_nil(performer.dismissed_at) and not performer.dismissed and
                not performer.archived,
            price_minor: offer.price_minor,
            inherits_price: offer.inherits_price,
            currency: offer.currency
          }
        }
      )

    case Repo.all(query) do
      [] ->
        {:error, :not_found}

      [{organization, _} | _] = rows ->
        offerings =
          for {_, %{price_minor: price, performer_visible: true} = offer} <- rows,
              not is_nil(price) do
            offer
            |> Map.delete(:performer_visible)
            |> Map.update!(:category, fn category -> if category[:id], do: category end)
          end

        {:ok, Map.put(organization, :offerings, offerings)}
    end
  end

  @doc false
  def note_target(
        %Membership{role: :owner, organization_id: organization_id},
        :service,
        service_id
      ),
      do: find(Service, organization_id, service_id)

  def note_target(%Membership{} = member, :service, service_id) when is_integer(service_id) do
    branch_ids = from(b in Access.branches(member), select: b.id)

    offerings =
      from(o in Offering,
        where:
          o.organization_id == ^member.organization_id and o.service_id == ^service_id and
            o.branch_id in subquery(branch_ids)
      )

    if Repo.exists?(restrict_offerings(offerings, member)),
      do: find(Service, member.organization_id, service_id),
      else: {:error, :not_found}
  end

  def note_target(
        %Membership{role: :owner, organization_id: organization_id},
        :performer,
        performer_id
      ),
      do: find(Performer, organization_id, performer_id)

  def note_target(%Membership{role: :performer} = membership, :performer, performer_id)
      when is_integer(performer_id) do
    membership
    |> Ritmica.Scheduling.Scope.performers()
    |> Repo.get(performer_id)
    |> Access.found()
  end

  def note_target(_, _, _), do: {:error, :not_found}

  defp restrict_offerings(query, %Membership{role: :performer} = member) do
    from(offer in query,
      join: p in subquery(Ritmica.Scheduling.Scope.performers(member)),
      on: p.id == offer.performer_id and p.organization_id == offer.organization_id
    )
  end

  defp restrict_offerings(query, _), do: query

  defp save(actor, organization_id, type, insert_or_update) do
    permission = if type in [:category, :service], do: :network_catalog, else: :manage

    OrganizationStorage.for_account(actor, organization_id, permission, fn context, _ ->
      opts = [prefix: OrganizationStorage.prefix(context)]

      with {:ok, record} <- insert_or_update.(opts),
           {:ok, _} <-
             Audit.record(actor, organization_id, "#{type}.saved", record.id, nil, nil, opts) do
        {:ok, record}
      end
    end)
  end

  defp lock_record(schema, org, id, opts \\ [])

  defp lock_record(schema, org, id, opts) when is_integer(id) do
    query =
      from(r in schema,
        where: r.organization_id == ^org and r.id == ^id,
        lock: "FOR NO KEY UPDATE"
      )

    query =
      if schema == Service,
        do: from(s in query, select_merge: %{photo_data: s.photo_data}),
        else: query

    Access.found(Repo.one(query, opts))
  end

  defp lock_record(_, _, _, _), do: {:error, :not_found}

  defp find(schema, organization_id, id) when is_integer(id),
    do: Access.found(Repo.get_by(schema, organization_id: organization_id, id: id))

  defp find(_, _, _), do: {:error, :not_found}
end
