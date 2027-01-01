defmodule Ritmica.Catalog do
  @moduledoc "Business-wide services, branch assignments and performer-specific local prices."
  import Ecto.Changeset
  import Ecto.Query
  alias Ritmica.Catalog.AssignmentRead

  alias Ritmica.{Access, Audit, OrganizationStorage, Repo}
  alias Ritmica.Catalog.{Assignments, BranchSettings, Category, Offering, Performer, Service}
  alias Ritmica.Catalog.{ServiceRead, Shared, RelationDirectory}
  alias Ritmica.RelationRead
  alias Ritmica.Organizations.Directory

  def create_performer(actor, organization_id, attrs) do
    save(actor, organization_id, :performer, fn opts ->
      with {:ok, org} <- Access.lock_organization(organization_id) do
        if org.mode == :master and Directory.managed?(org.id) and
             Repo.exists?(from(p in Performer, where: p.organization_id == ^org.id), opts) do
          {:error, :mode_restricted}
        else
          %Performer{organization_id: organization_id}
          |> Performer.changeset(attrs)
          |> Repo.insert(opts)
        end
      end
    end)
  end

  def update_performer(actor, organization_id, performer_id, attrs, expected \\ :any) do
    save(actor, organization_id, :performer, fn opts ->
      with {:ok, performer} <- lock_record(Performer, organization_id, performer_id, opts),
           :ok <- active_performer(performer),
           :ok <- Repo.check_revision(performer, expected) do
        changeset = Performer.changeset(performer, attrs)

        with {:ok, updated} <- Repo.update(changeset) do
          if Map.has_key?(changeset.changes, :photo_data),
            do: Ritmica.Media.invalidate_legacy(organization_id, performer_id)

          {:ok, updated}
        end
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
      |> category_default(organization_id)
      |> Repo.insert(opts)
    end)
  end

  def update_category(actor, organization_id, category_id, attrs, expected \\ :any) do
    save(actor, organization_id, :category, fn opts ->
      with {:ok, category} <- lock_record(Category, organization_id, category_id, opts),
           :ok <- network_owned(category),
           :ok <- Repo.check_revision(category, expected) do
        changeset = Category.changeset(category, attrs) |> category_default(organization_id)

        with :ok <- category_scope(changeset, organization_id, nil, opts),
             do: Repo.update(changeset)
      end
    end)
  end

  def delete_category(actor, org, branch, id, revision)
      when is_integer(id) and is_binary(revision) do
    permission = if is_nil(branch), do: :network_catalog, else: :edit_branch

    Access.run_locked(actor, org, permission, "FOR NO KEY UPDATE", fn member ->
      with :ok <- category_delete_scope(member, branch),
           {:ok, category} <- lock_record(Category, org, id),
           true <-
             category.owner_branch_id == branch or
               (category.unified and Ritmica.Permissions.available?(member, :network_catalog)),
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
      BranchSettings.category_used?(org, id, opts) ->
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
      with {:ok, ids} <- Ritmica.Access.BranchTargets.targets(member, nil, targets),
           {:ok, category} <-
             if(item,
               do: update_category(actor, org, item.id, attrs, revision),
               else: create_category(actor, org, attrs)
             ),
           :ok <- BranchSettings.category_assignments_fit(org, category.id, ids) do
        Repo.update(change(category, branch_ids: ids))
      end
    end)
  end

  def list_categories(actor, organization_id) do
    Access.run(actor, organization_id, :network_catalog, fn _ ->
      {:ok, Repo.all(ordered_categories(organization_id))}
    end)
  end

  defp network_owned(%{owner_branch_id: nil, unified: false}), do: :ok
  defp network_owned(_), do: {:error, :not_found}

  defdelegate move_branch_category(actor, org, branch, source, target), to: BranchSettings
  defdelegate set_branch_visibility(actor, org, branch, kind, id, visible), to: BranchSettings

  def branch_categories(actor, org, branch, opts \\ []) do
    permission = if opts[:include_hidden], do: :branch_settings, else: :catalog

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

  def save_branch_category(actor, org, branch, id, attrs, expected),
    do: save_branch_item(actor, org, branch, Category, id, attrs, expected)

  def save_branch_item(actor, org, branch, schema, id, attrs, expected)
      when schema in [Category, Service] do
    Access.run_locked(actor, org, :edit_branch, "FOR NO KEY UPDATE", fn member ->
      with {:ok, _} <- Assignments.lock_branch(member, branch),
           {:ok, record} <- branch_item(schema, org, branch, id),
           :ok <-
             if(id && expected == :any,
               do: {:error, :stale_editor},
               else: Repo.check_revision(if(id, do: record), expected)
             ),
           changeset <- schema.changeset(record, attrs) |> category_default(org),
           {:ok, changeset} <- Shared.prepare(actor, org, branch, changeset, attrs),
           :ok <- category_scope(changeset, org, get_field(changeset, :owner_branch_id)),
           {:ok, item} <- Repo.insert_or_update(changeset),
           {:ok, item} <- save_pass_types(changeset, item, []),
           :ok <- Shared.sync(item, record, branch),
           :ok <- Assignments.assign_new_service(actor, item, id, branch),
           {:ok, item} <- lock_record(schema, org, item.id),
           {:ok, item} <- save_branch_service_spaces(actor, item, branch, attrs),
           :ok <- first_owner_performer(member, item, id, branch),
           {:ok, _} <-
             Audit.record(
               actor,
               org,
               cond do
                 item.unified and !record.unified -> "branch_catalog.shared"
                 !item.unified and record.unified -> "branch_catalog.localized"
                 true -> "branch_catalog.saved"
               end,
               item.id,
               branch,
               if(schema == Category, do: "category", else: "service")
             ) do
        {:ok, item}
      end
    end)
  end

  defp save_branch_service_spaces(actor, %Service{} = service, branch, attrs) do
    assignments = Map.get(attrs, "space_ids", Map.get(attrs, :space_ids, %{}))

    case Assignments.set_service_spaces(
           actor,
           service.organization_id,
           service.id,
           [branch],
           assignments
         ) do
      {:ok, true} -> service |> change(updated_at: DateTime.utc_now()) |> Repo.update()
      {:ok, false} -> {:ok, service}
      error -> error
    end
  end

  defp save_branch_service_spaces(_, item, _, _), do: {:ok, item}

  defdelegate service_space_options(actor, org, scope), to: ServiceRead

  defp branch_item(schema, org, branch, nil),
    do: {:ok, struct(schema, organization_id: org, owner_branch_id: branch)}

  defp branch_item(schema, org, branch, id) do
    case lock_record(schema, org, id) do
      {:ok, %{owner_branch_id: ^branch}} = result -> result
      {:ok, %{unified: true}} = result -> result
      _ -> {:error, :not_found}
    end
  end

  defp category_default(%{data: %Category{id: nil}} = changes, org) do
    if Directory.managed?(org) and is_nil(get_field(changes, :format)),
      do: put_change(changes, :format, "individual"),
      else: changes
  end

  defp category_default(%{data: %Category{}} = changes, org) do
    if changed?(changes, :format) and Directory.managed?(org),
      do: validate_required(changes, :format),
      else: changes
  end

  defp category_default(changes, _), do: changes

  defp category_scope(changeset, org, branch, opts \\ [])

  defp category_scope(%{data: %Service{}, valid?: true} = changeset, org, branch, opts) do
    modes = get_change(changeset, :payment_modes) || []

    cond do
      "online" in modes and not Ritmica.Blocks.enabled?(org, :payments) ->
        {:error, :block_disabled}

      ("pass" in modes or get_change(changeset, :pass_type_ids) not in [nil, []] or
         get_change(changeset, :active_pass_only) == true) and
          not Ritmica.Blocks.enabled?(org, :passes_and_gift_cards) ->
        {:error, :block_disabled}

      get_field(changeset, :active_pass_only) == true and
          get_field(changeset, :service_type) != "group" ->
        {:error, add_error(changeset, :active_pass_only, "requires a group service")}

      true ->
        validate_category_scope(get_field(changeset, :category_id), changeset, org, branch, opts)
    end
  end

  defp category_scope(%{data: %Category{id: id}} = changeset, org, _, opts) when is_integer(id) do
    if changed?(changeset, :format) and BranchSettings.category_used?(org, id, opts) do
      {:error, add_error(changeset, :format, "cannot change while services use this category")}
    else
      :ok
    end
  end

  defp category_scope(_, _, _, _), do: :ok

  defp validate_category_scope(nil, changeset, org, _, _) do
    if Directory.managed?(org),
      do: {:error, add_error(changeset, :category_id, "is required")},
      else: :ok
  end

  defp validate_category_scope(category, changeset, org, branch, opts) do
    # Older studio versions are readable while a migration is pending.
    query =
      from(c in Category,
        where: c.id == ^category and c.organization_id == ^org,
        select: %{
          owner_branch_id: c.owner_branch_id,
          branch_ids: fragment("CASE WHEN ? THEN '{}' ELSE ? END", c.unified, c.branch_ids),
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
    if Repo.aggregate(
         from(b in subquery(Ritmica.Organizations.Directory.branch_directory()),
           where: b.organization_id == ^org
         ),
         :count
       ) == 1 and
         not Repo.exists?(from(p in Performer, where: p.organization_id == ^org)) do
      name = Repo.get!(Ritmica.Catalog.Actor, actor).name

      with {:ok, performer} <- create_performer(actor, org, %{name: name}),
           {:ok, _} <- link_performer_account(actor, org, performer.id, actor),
           {:ok, _} <- assign_performer(actor, org, branch, performer.id),
           do: :ok
    else
      :ok
    end
  end

  defp first_owner_performer(_, _, _, _), do: :ok

  defp ordered_categories(org) do
    from(c in Category,
      where: c.organization_id == ^org and is_nil(c.owner_branch_id),
      order_by: [asc_nulls_last: c.position, asc: c.id]
    )
    |> Category.with_details()
  end

  def discount_services(actor, org) do
    Access.run(actor, org, :network_catalog, fn _ ->
      {:ok,
       Repo.all(
         from(s in Service,
           where: s.organization_id == ^org and is_nil(s.owner_branch_id),
           order_by: s.id,
           select: map(s, [:id, :name, :category_id])
         )
       )}
    end)
  end

  def benefit_service_options(actor, org) do
    Access.run_in_block(actor, org, :shared_benefits, :passes_and_gift_cards, fn _ ->
      {:ok,
       Repo.all(
         from(s in Service,
           where: s.organization_id == ^org and is_nil(s.owner_branch_id),
           select: struct(s, [:id, :name]),
           order_by: s.id
         )
       )}
    end)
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

      {:ok,
       Ritmica.Catalog.ServicePassTypes.attach_types(
         organization_id,
         Repo.all(ServiceRead.with_details(query))
       )}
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
          from(p in visible_performers(membership),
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
            select_merge: %{
              photo_data: p.photo_data,
              schedule_color: fragment("to_jsonb(?) ->> 'schedule_color'", p)
            }
          )
        )
      )
    end)
  end

  def list_performers(actor, organization_id, opts \\ []) do
    Access.run(actor, organization_id, :manage, fn _ ->
      query =
        from(p in Performer,
          where: p.organization_id == ^organization_id,
          order_by: p.id,
          select_merge: %{schedule_color: fragment("to_jsonb(?) ->> 'schedule_color'", p)}
        )

      query =
        if opts[:include_dismissed], do: query, else: where(query, [p], is_nil(p.dismissed_at))

      query =
        if opts[:with_photos],
          do: from(p in query, select_merge: %{photo_data: p.photo_data}),
          else: query

      {:ok, Repo.all(query)}
    end)
  end

  def team_candidates(actor, org) do
    Access.run(actor, org, :manage, fn _ ->
      {:ok,
       Repo.all(
         from(p in Performer,
           where: p.organization_id == ^org,
           select: map(p, [:id, :name, :account_id, :dismissed_at])
         )
       )}
    end)
  end

  def team_details(_, _, []), do: {:ok, %{}}

  def team_details(actor, org, ids) do
    Access.run(actor, org, :manage, fn _ ->
      rows =
        Repo.all(
          from(p in Performer,
            where: p.organization_id == ^org and p.id in ^ids,
            select: {p.id, %{photo: p.thumbnail_data, position: p.position}}
          )
        )

      {:ok, Map.new(rows)}
    end)
  end

  def performer_assignments(actor, org), do: assignments(actor, org, :performer)

  def gallery_original(actor, org, scope, service, id) do
    permission = if scope == :network, do: :network_catalog, else: :branch_settings

    Access.run(actor, org, permission, fn member ->
      with {:ok, base} <- directory_scope(member, org, scope),
           {sources, photos, legacy} <-
             Repo.one(
               from(s in base,
                 where: s.id == ^service,
                 select: {s.gallery_sources, s.gallery, s.photo_data}
               )
             ) do
        original =
          (sources || %{})[id] ||
            Enum.find_value(photos || [], fn item -> if item["id"] == id, do: item["data"] end)

        Access.found(original || if(id == "legacy" and photos in [nil, []], do: legacy))
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  def service_directory(actor, org, scope, filters) do
    query = filters.query

    if is_binary(query) and byte_size(query) <= 640 and String.valid?(query) and
         String.length(query) <= 160 and not String.contains?(query, <<0>>) do
      read_directory(actor, org, scope, filters)
    else
      {:error, :invalid_filters}
    end
  end

  defp read_directory(actor, org, scope, filters) do
    permission = if scope == :network, do: :network_catalog, else: :branch_settings

    Access.run(actor, org, permission, fn member ->
      with {:ok, base} <- directory_scope(member, org, scope),
           :ok <- check_directory_location(member, scope, filters.location) do
        require Ritmica.Search

        rows =
          if filters.category,
            do: where(base, [s], s.category_id == ^filters.category),
            else: base

        rows =
          if filters.query == "",
            do: rows,
            else: where(rows, [s], Ritmica.Search.contains_ci(s.name, ^filters.query))

        rows =
          if scope == :network && filters.location do
            from(s in rows,
              join: a in "service_branches",
              on: a.organization_id == s.organization_id and a.service_id == s.id,
              where: a.branch_id == ^filters.location and a.active == true
            )
          else
            rows
          end

        {:ok,
         %{
           filtered: directory_rows(rows, scope),
           services: directory_details(base, scope, org, filters.selected),
           service_options: directory_options(base, scope),
           all_unified: scope == :network and not Repo.exists?(where(base, [s], not s.unified))
         }}
      end
    end)
  end

  @option_fields ~w(id name owner_branch_id category_id duration_minutes unified)a
  @row_fields @option_fields ++ [:price_min_minor, :updated_at, :photo_data]

  defp directory_options(_, :network), do: []

  defp directory_options(base, _),
    do: Repo.all(from(s in base, select: struct(s, @option_fields)))

  defp directory_rows(rows, scope) do
    from(s in rows, select: struct(s, @row_fields))
    |> with_visibility(scope)
    |> Repo.all()
  end

  defp directory_details(_, _, _, []), do: []

  defp directory_details(base, scope, org, ids) do
    from(s in base, where: s.id in ^ids, select_merge: %{photo_data: s.photo_data})
    |> with_visibility(scope)
    |> ServiceRead.with_details()
    |> Repo.all()
    |> then(&Ritmica.Catalog.ServicePassTypes.attach_types(org, &1))
  end

  defp with_visibility(query, :network), do: query
  defp with_visibility(query, _), do: select_merge(query, [_, a], %{branch_visible: a.visible})

  defp check_directory_location(member, :network, id) when not is_nil(id) do
    with {:ok, _} <- Access.branch(member, id), do: :ok
  end

  defp check_directory_location(_, _, _), do: :ok

  defp directory_scope(_, org, :network),
    do:
      {:ok,
       from(s in Service,
         where: s.organization_id == ^org and is_nil(s.owner_branch_id),
         order_by: s.id
       )}

  defp directory_scope(member, org, id) do
    with {:ok, branch} <- Access.branch(member, id) do
      {:ok,
       from(s in Service,
         join: a in "service_branches",
         on: a.service_id == s.id and a.organization_id == s.organization_id,
         where: s.organization_id == ^org and a.branch_id == ^branch.id and a.active == true,
         order_by: [s.name, s.id]
       )}
    end
  end

  def directory_staff(actor, org) do
    Access.run(actor, org, :catalog, fn member ->
      rows =
        from(p in visible_performers(member),
          join: a in "performer_branches",
          on: a.performer_id == p.id and a.organization_id == p.organization_id,
          where:
            is_nil(p.dismissed_at) and a.active == true and
              a.branch_id in subquery(select(Access.branches(member), [b], b.id)),
          order_by: [p.name, p.id],
          select: {a.branch_id, struct(p, [:id, :name, :position, :thumbnail_data])}
        )

      {:ok, Enum.group_by(Repo.all(rows), &elem(&1, 0), &elem(&1, 1))}
    end)
  end

  def branch_service_definitions(actor, org, b) do
    ServiceRead.branch_service_definitions(actor, org, b)
    |> location_cards(:a, b, :location_services, :service, [:name, :branch_visible], %{})
  end

  def branch_performers(actor, org, b, opts \\ []) do
    ServiceRead.branch_performers(actor, org, b, opts)
    |> location_cards(:a, b, :location_performers, :performer, [:name], %{
      include_dismissed: opts[:include_dismissed] == true
    })
  end

  def create_service(actor, organization_id, attrs) do
    save(actor, organization_id, :service, fn opts ->
      changeset = Service.changeset(%Service{organization_id: organization_id}, attrs)

      with :ok <- category_scope(changeset, organization_id, nil, opts),
           {:ok, service} <- Repo.insert(changeset, opts),
           do: save_pass_types(changeset, service, opts)
    end)
  end

  def update_service(actor, organization_id, service_id, attrs, expected \\ :any) do
    save(actor, organization_id, :service, fn opts ->
      with {:ok, service} <- lock_record(Service, organization_id, service_id, opts),
           :ok <- network_owned(service),
           :ok <- Repo.check_revision(service, expected) do
        changeset = Service.changeset(service, attrs)

        with :ok <- category_scope(changeset, organization_id, nil, opts),
             {:ok, service} <- Repo.update(changeset),
             do: save_pass_types(changeset, service, opts)
      end
    end)
  end

  defp save_pass_types(changeset, %Service{} = service, opts) do
    case fetch_change(changeset, :pass_type_ids) do
      {:ok, ids} when is_list(ids) ->
        org = service.organization_id

        query =
          from(t in Ritmica.Catalog.BenefitTerms,
            where: t.organization_id == ^org and t.kind == :pass and t.id in ^ids,
            select: t.id,
            lock: "FOR SHARE"
          )

        query =
          if service.owner_branch_id,
            do: Ritmica.Catalog.ProductScope.available(query, service.owner_branch_id),
            else: from(t in query, where: is_nil(t.owner_branch_id))

        allowed = Repo.all(query, opts) |> Enum.sort()

        if Ritmica.RelationRead.enabled?(:m) do
          :ok =
            Ritmica.RelationRead.grouped(
              Ritmica.Catalog.RelationDirectory,
              {:catalog, :selectable_pass_types},
              {:service, service.id},
              Enum.map(allowed, &{:benefit_type, &1})
            )
        end

        if Enum.sort(ids) == allowed and
             (ids == [] or service.active_pass_only == true or
                "pass" in (service.payment_modes || [])) do
          Repo.delete_all(
            from(t in "service_pass_types",
              where: t.organization_id == ^org and t.service_id == ^service.id
            ),
            opts
          )

          Repo.insert_all(
            "service_pass_types",
            Enum.map(ids, &%{organization_id: org, service_id: service.id, benefit_type_id: &1}),
            opts
          )

          {:ok, service}
        else
          {:error, add_error(changeset, :pass_type_ids, "invalid pass selection")}
        end

      :error ->
        {:ok, service}

      _ ->
        {:error, add_error(changeset, :pass_type_ids, "is invalid")}
    end
  end

  defp save_pass_types(_, record, _), do: {:ok, record}

  def put_offering(actor, org, branch, performer, service, attrs)
      when is_integer(branch) and is_integer(performer) and is_integer(service) do
    Ritmica.Access.for_account(actor, org, :manage, fn context, member ->
      opts = [prefix: OrganizationStorage.prefix(context)]

      offering = %Offering{
        organization_id: org,
        branch_id: branch,
        performer_id: performer,
        service_id: service
      }

      with {:ok, _} <- Assignments.lock_branch(member, branch, opts),
           :ok <- Assignments.legacy_assignment(actor, offering, opts),
           {:ok, definition} <- lock_record(Service, org, service, opts),
           {:ok, attrs} <- Shared.terms(definition, attrs),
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
           {:ok, definition} <-
             branch_item(Service, org, if(scope == :branch, do: branch), service),
           :ok <- Repo.check_revision(definition, Map.get(attrs, :service_revision, :any)),
           {:ok, attrs} <- Shared.terms(definition, attrs),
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

  def branch_services(actor, org, branch_id, service_opts \\ []) do
    ServiceRead.with_branch_offerings(actor, org, branch_id, fn query, opts ->
      ids = from(o in query, select: o.service_id)

      services =
        from(s in Service,
          where: s.organization_id == ^org and s.id in subquery(ids),
          order_by: s.name
        )

      services =
        if service_opts[:with_terms], do: ServiceRead.with_terms(services), else: services

      {:ok, Repo.all(services, opts)}
    end)
  end

  def list_offerings(actor, org, b) do
    ServiceRead.list_offerings(actor, org, b)
    |> location_cards(
      :p,
      b,
      :location_offerings,
      :offering,
      [:performer_id, :service_id, :price_minor, :currency],
      %{}
    )
  end

  defp location_cards({:ok, cards} = result, group, b, key, type, fields, filters) do
    enabled = if group == :a, do: Assignments.enabled?(type), else: RelationRead.enabled?(group)

    if enabled do
      q = %{key: {:catalog, key}, scope: :location, filters: filters}
      items = for card <- cards, do: %{target: {type, card.id}, fields: Map.take(card, fields)}
      with :ok <- RelationRead.pages(RelationDirectory, q, {:location, b}, items), do: result
    else
      result
    end
  end

  defp location_cards(error, _, _, _, _, _, _), do: error

  @doc false
  def journal_catalog(%Access{} = member, branch) do
    ids = from(o in ServiceRead.branch_offerings(member, branch), select: o.service_id)

    # A matching active performer and category also prove the three Pro setup checks.
    staff =
      from(p in Ritmica.Catalog.Performer,
        where:
          p.organization_id == ^member.organization_id and not p.archived and
            is_nil(p.dismissed_at),
        select: 1
      )

    rows =
      Repo.all(
        from(s in Service,
          left_join: c in Ritmica.Catalog.Category,
          on: c.organization_id == s.organization_id and c.id == s.category_id,
          where: s.organization_id == ^member.organization_id and s.id in subquery(ids),
          order_by: s.name,
          select:
            {struct(s, [
               :id,
               :name,
               :service_type,
               :category_id,
               :duration_minutes,
               :buffer_before_minutes,
               :buffer_after_minutes
             ]), not is_nil(c.id) and exists(staff)}
        )
      )

    {Enum.map(rows, &elem(&1, 0)), Enum.any?(rows, &elem(&1, 1))}
  end

  def booking_card(org, [%{branch: branch} | _] = offers) do
    if Enum.all?(offers, &(&1.branch.id == branch.id)), do: Directory.booking_card(org, branch.id)
  end

  @doc "Portfolio for an already resolved, single-location public offer list."
  def public_works(org, [%{branch: branch} | _] = offers, key) do
    allowed = Enum.map(offers, &to_string(&1.performer.id))

    if (key == "location" or key in allowed) and Enum.all?(offers, &(&1.branch.id == branch.id)),
      do: Directory.public_works(org, branch.id, key, allowed),
      else: []
  end

  def public_gallery_asset(org, {:branch, branch, id, directions?}, key),
    do: Directory.public_gallery_asset(org, branch, nil, id, key, directions?)

  def public_gallery_asset(org, {:work, branch, performer, id}, key),
    do: Directory.public_gallery_asset(org, branch, to_string(performer), id, key, false)

  def public_gallery_asset(org, {:avatar, branch}, _key),
    do: {nil, nil, nil, Directory.public_avatar_asset(org, branch)}

  def public_gallery_asset(org, {:service, _branch, service, "legacy"}, _key) do
    data =
      Repo.one(
        from(s in Service,
          where: s.organization_id == ^org and s.id == ^service,
          select: s.photo_data
        ),
        log: false
      )

    {nil, nil, nil, data}
  end

  def public_gallery_asset(org, {:service, _branch, service, id}, key) do
    Repo.one(
      from(s in Service,
        where: s.organization_id == ^org and s.id == ^service,
        inner_lateral_join:
          photo in fragment(
            """
            SELECT item FROM jsonb_array_elements(?) AS photo(item)
            WHERE coalesce(item->>'id', 'legacy-' || md5(item->>'data')) = ?
            LIMIT 1
            """,
            s.gallery,
            ^id
          ),
        on: true,
        select: {
          fragment(
            "CASE WHEN jsonb_exists(?, 'large') THEN ? ->> ? END",
            photo.item,
            photo.item,
            ^key
          ),
          fragment(
            "CASE WHEN NOT jsonb_exists(?, 'large') AND jsonb_typeof(? -> 'crop') = 'object' THEN ? ->> (? ->> 'id') END",
            photo.item,
            photo.item,
            s.gallery_sources,
            photo.item
          ),
          fragment(
            "CASE WHEN NOT jsonb_exists(?, 'large') THEN ? -> 'crop' END",
            photo.item,
            photo.item
          ),
          fragment(
            "CASE WHEN NOT jsonb_exists(?, 'large') THEN ? ->> 'data' END",
            photo.item,
            photo.item
          )
        }
      ),
      log: false
    )
  end

  def public_catalog(slug) when is_binary(slug) do
    slug = Directory.normalize_slug(slug)

    query =
      from(o in subquery(Directory.company_directory()),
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
    do:
      public_catalog_for(
        org,
        from(o in subquery(Directory.company_directory()), where: o.id == ^org)
      )

  defp public_catalog_for(org, query) do
    OrganizationStorage.run(org, fn -> public_catalog_query(query) end)
  end

  def public_revision(org) do
    Repo.one(
      from(r in "public_catalog_revisions",
        join: o in subquery(Directory.company_directory()),
        on: o.id == r.organization_id,
        where: r.organization_id == ^org,
        select: {r.revision, o.booking_english, o.translations}
      )
    )
  end

  defp public_catalog_query(organizations) do
    # Resolve visibility and build the public projection in a single database snapshot.
    prefix = Repo.organization_prefix() || "public"

    active_offers =
      from(offer in Offering,
        as: :offering,
        where: ^AssignmentRead.available(:offering),
        join: person in Performer,
        on: person.id == offer.performer_id and person.organization_id == offer.organization_id,
        join: item in Service,
        on: item.id == offer.service_id and item.organization_id == offer.organization_id,
        where:
          person.booking_visible and item.booking_visible and not person.archived and
            not person.dismissed and is_nil(person.dismissed_at),
        join: b in subquery(Directory.bookable_branches()),
        on: b.id == offer.branch_id and b.organization_id == offer.organization_id
      )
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
        left_join: branch in subquery(Directory.catalog_branches(prefix)),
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
          map(o, [:slug, :name, :booking_english, :translations]),
          %{
            branch:
              map(branch, [
                :id,
                :name,
                :translations,
                :time_zone,
                :address,
                :booking_horizon_days,
                :cancellation_notice_minutes,
                :landmarks,
                :directions,
                :map_url,
                :map_point,
                :has_map_preview,
                :media,
                :description
              ]),
            category: map(category, [:id, :name, :translations]),
            service:
              merge(
                map(service, [
                  :id,
                  :name,
                  :public_description,
                  :translations,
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
                %{
                  preparation: fragment("to_jsonb(?) ->> 'preparation'", service),
                  payment_modes: fragment("to_jsonb(?) -> 'payment_modes'", service),
                  active_pass_only:
                    fragment(
                      "coalesce((to_jsonb(?) ->> 'active_pass_only')::boolean,false)",
                      service
                    ),
                  gallery:
                    fragment(
                      """
                      coalesce((SELECT jsonb_agg(jsonb_build_object(
                        'id', coalesce(item->>'id', 'legacy-' || md5(item->>'data'))
                      ) ORDER BY ord) FROM jsonb_array_elements(?)
                      WITH ORDINALITY AS photos(item, ord)),
                      CASE WHEN ? IS NOT NULL THEN jsonb_build_array(jsonb_build_object('id','legacy'))
                      ELSE '[]'::jsonb END)
                      """,
                      service.gallery,
                      service.photo_data
                    )
                }
              ),
            performer:
              merge(
                map(performer, [
                  :id,
                  :name,
                  :translations,
                  :public_description,
                  :specialization,
                  :position
                ]),
                %{photo_available: not is_nil(performer.thumbnail_data)}
              ),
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
        %Access{role: :owner, organization_id: organization_id},
        :service,
        service_id
      ),
      do: find(Service, organization_id, service_id)

  def note_target(%Access{} = member, :service, service_id) when is_integer(service_id) do
    branch_ids = from(b in Access.branches(member), select: b.id)

    offerings =
      from(o in Offering,
        where:
          o.organization_id == ^member.organization_id and o.service_id == ^service_id and
            o.branch_id in subquery(branch_ids)
      )

    if Repo.exists?(ServiceRead.restrict_offerings(offerings, member)),
      do: find(Service, member.organization_id, service_id),
      else: {:error, :not_found}
  end

  def note_target(
        %Access{role: :owner, organization_id: organization_id},
        :performer,
        performer_id
      ),
      do: find(Performer, organization_id, performer_id)

  def note_target(%Access{role: :performer} = membership, :performer, performer_id)
      when is_integer(performer_id) do
    membership
    |> visible_performers()
    |> Repo.get(performer_id)
    |> Access.found()
  end

  def note_target(_, _, _), do: {:error, :not_found}

  defp save(actor, organization_id, type, insert_or_update) do
    permission = if type in [:category, :service], do: :network_catalog, else: :manage

    Ritmica.Access.for_account(actor, organization_id, permission, fn context, _ ->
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
      case schema do
        Service ->
          from(s in query,
            select_merge: %{
              photo_data: s.photo_data,
              gallery_sources: fragment("to_jsonb(?) -> 'gallery_sources'", s)
            }
          )
          |> ServiceRead.with_details()

        Performer ->
          from(p in query, select_merge: %{photo_data: p.photo_data})

        Category ->
          Category.with_details(query)

        _ ->
          query
      end

    Access.found(Repo.one(query, opts))
  end

  defp lock_record(_, _, _, _), do: {:error, :not_found}

  defp find(schema, organization_id, id) when is_integer(id),
    do: Access.found(Repo.get_by(schema, organization_id: organization_id, id: id))

  defp find(_, _, _), do: {:error, :not_found}

  def staff_photo_variant(actor, org, id, variant, asset_id) do
    # A branch-visible employee is visible in the scheduling/journal UI. The
    # company owner can also view a profile that has not been assigned yet.
    Access.run(actor, org, :member, fn membership ->
      performers = from(p in visible_performers(membership), where: p.id == ^id)

      visible =
        if membership.role == :owner do
          performers
        else
          branches = from(b in Access.branches(membership), select: b.id)

          from(p in performers,
            join: a in "performer_branches",
            on: a.organization_id == p.organization_id and a.performer_id == p.id,
            where: a.active and a.branch_id in subquery(branches),
            distinct: true
          )
        end

      if Repo.exists?(visible),
        do: Ritmica.Media.active_variant(org, id, variant, asset_id),
        else: {:error, :not_found}
    end)
  end

  defdelegate replace_assignments(actor, org, type, id, branches, revision, token),
    to: Assignments,
    as: :replace

  defdelegate preview_assignments(actor, org, type, id, branches, revision),
    to: Assignments,
    as: :preview

  def assignments(actor, org, kind) do
    if Assignments.enabled?(kind) do
      with {:ok, rows} <- AssignmentRead.pairs(actor, org, kind) do
        {key, type} =
          case kind do
            :service -> {:service_assignments, :service_assignment}
            :performer -> {:performer_assignments, :performer_assignment}
          end

        refs = for pair <- rows, do: {type, pair}

        with :ok <-
               RelationRead.grouped(RelationDirectory, {:catalog, key}, {:company, org}, refs),
             do: {:ok, AssignmentRead.group(rows)}
      end
    else
      AssignmentRead.list(actor, org, kind)
    end
  end

  def service_placements(actor, org, service, scope) do
    with {:ok, places} = result <- ServiceRead.placements(actor, org, service, scope) do
      if RelationRead.enabled?(:p) do
        source = {:service, service}

        q =
          if scope == :network,
            do: %{key: {:catalog, :service_placements}, scope: :network},
            else: %{key: {:catalog, :local_placements}, scope: :location}

        items =
          for {id, place} <- Enum.sort_by(places, &elem(&1, 0)),
              do: %{target: {:location, id}, fields: Map.drop(place, [:people])}

        with :ok <- RelationRead.pages(RelationDirectory, q, source, items),
             :ok <- check_people(source, places, scope),
             do: result
      else
        result
      end
    end
  end

  defp check_people(source, places, scope) do
    cond do
      Enum.any?(places, fn {_, p} -> not p.staff_readable and p.people != [] end) ->
        {:error, :forbidden}

      Enum.any?(places, fn {_, p} -> p.staff_readable end) ->
        people = Ritmica.Catalog.Relations.placement_people(places)
        items = for p <- people, do: %{target: {:performer, p.id}, fields: %{name: p.name}}

        query =
          if scope == :network,
            do: %{key: {:catalog, :service_performers}, scope: :network},
            else: %{key: {:catalog, :local_service_performers}, scope: :location}

        RelationRead.pages(RelationDirectory, query, source, items)

      true ->
        :ok
    end
  end

  def customer_performer_ids(%Access{role: :performer} = member) do
    from(p in Ritmica.Catalog.ScheduleStaff.performers(member),
      select: %{id: p.id, organization_id: p.organization_id}
    )
  end

  defp visible_performers(member), do: Ritmica.Catalog.ScheduleStaff.performers(member)
  defdelegate booking_policy(branch, id, lock? \\ false), to: ServiceRead, as: :apply_policy
  defdelegate inherit_branch(branch), to: Shared

  def booking_terms!(id) do
    service = Repo.get!(ServiceRead.with_terms(Service), id)
    [service] = Ritmica.Catalog.ServicePassTypes.attach_types(service.organization_id, [service])

    service
    |> Map.take(
      ~w(pass_type_ids active_pass_only payment_modes receipt_name reminder_interval auto_redeem pass_required prepayment_required trial_enabled trial_price_minor)a
    )
  end

  defdelegate setup_catalog(actor, org, branch), to: Ritmica.Catalog.SetupCatalog, as: :read

  def setup_step(org, mode) do
    cond do
      mode == :pro and
          not Repo.exists?(
            from(p in Ritmica.Catalog.Performer,
              where: p.organization_id == ^org and not p.archived and is_nil(p.dismissed_at)
            )
          ) ->
        :create_staff

      mode == :pro and
          not Repo.exists?(from(c in Ritmica.Catalog.Category, where: c.organization_id == ^org)) ->
        :create_category

      not Repo.exists?(from(s in Ritmica.Catalog.Service, where: s.organization_id == ^org)) ->
        :create_service

      true ->
        nil
    end
  end

  defdelegate week_offers(branch, service, performer, scope),
    to: Ritmica.Catalog.ScheduleOffers,
    as: :for_week

  defdelegate schedule_offers(branch, service, performer, scope, lock?),
    to: Ritmica.Catalog.ScheduleOffers,
    as: :for_service

  def session_defaults!(id),
    do: Repo.get!(from(s in Service, select: %{name: s.name, capacity: s.capacity}), id)

  def service_type?(id, type),
    do: Repo.exists?(from(s in Service, where: s.id == ^id and s.service_type == ^type))

  def group_capacities([], _org), do: %{}

  def group_capacities(ids, org) do
    Repo.all(
      from(s in Ritmica.Catalog.Service,
        where: s.organization_id == ^org and s.id in ^ids,
        select: {s.id, s.capacity}
      )
    )
    |> Map.new()
  end

  defdelegate online_allowed?(modes), to: Service

  def checkout_services(org, mode) do
    services = from(s in Service, where: s.organization_id == ^org)

    case mode do
      :lock -> ServiceRead.with_terms(from(s in services, lock: "FOR NO KEY UPDATE"))
      :list -> ServiceRead.with_terms(from(s in services, order_by: s.name))
      :names -> services
    end
  end

  def sync_service_flag(org, service_id, required, opts) do
    Repo.update_all(
      from(s in Service,
        where:
          s.organization_id == ^org and s.id == ^service_id and s.prepayment_required != ^required
      ),
      [set: [prepayment_required: required, updated_at: DateTime.utc_now()]],
      opts
    )
  end
end
