defmodule Ritmica.Publication do
  @moduledoc "Versioned public form and template content. Staff commands use trusted account IDs."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Catalog, OrganizationStorage, Organizations, Repo, SiteAddresses}
  alias Ritmica.Organizations.Branch

  alias Ritmica.Publication.{
    ConditionalPaths,
    IndividualScenario,
    LegacyTransition,
    PublishedForm,
    PublishReviewed
  }

  def review_organization(actor, org) do
    with {:ok, member} <- Access.authorize(actor, org, :manage),
         {:ok, organization} <- Access.found(Repo.get(Organizations.Organization, org)) do
      {:ok, member, organization}
    end
  end

  def editor_organization(actor, org) do
    with {:ok, member} <- Access.authorize(actor, org, :publication),
         {:ok, organization} <- Access.found(Repo.get(Organizations.Organization, org)) do
      permissions =
        Map.take(member, [
          :role,
          :role_profile,
          :custom_role,
          :all_branches,
          :manage_notifications,
          :refund_payments,
          :view_contacts
        ])

      {:ok, Map.merge(organization, permissions)}
    end
  end

  @paths ~w(service_first performer_first time_first free_order preselected group_schedule)
  @blocks ~w(home services team contacts booking)
  @defaults %{
    "blocks" => %{"booking" => %{}},
    "theme" => %{},
    "locale" => "ru",
    "analytics_enabled" => false,
    "fields" => [%{"key" => "name", "required" => true}, %{"key" => "phone", "required" => true}],
    "consents" => [],
    "origins" => [],
    "paths" => @paths,
    "branding" => true,
    "contact_required" => false,
    "telegram" => false,
    "email_login" => false,
    "vk" => true,
    "call" => true,
    "sms" => true
  }

  defmodule Page do
    use Ecto.Schema

    schema "publications" do
      field(:organization_id, :id)
      field(:slug, :string, default: "form")
      field(:name, :string, default: "Основная форма")
      # The original database column records the permanent /form address.
      field(:default_path, :boolean, source: :legacy, default: true)
      field(:archived_at, :utc_datetime_usec)
      field(:schema_version, :integer, default: 1)
      field(:draft, :map)
      field(:version_id, :id)
      field(:revision, :integer, default: 1)
      field(:ready_revision, :integer)
      field(:ready_by, :id)
      field(:ready_at, :utc_datetime_usec)
      field(:ready_source, :string)
      field(:ready_reason, :string, redact: true)
      field(:draft_by, :id)
      field(:draft_at, :utc_datetime_usec)
    end
  end

  defmodule Version do
    use Ecto.Schema

    schema "publication_versions" do
      field(:organization_id, :id)
      field(:form_id, :id)
      field(:number, :integer)
      field(:schema_version, :integer, default: 1)
      field(:content, :map)
      field(:draft_revision, :integer)
      field(:release_key, :string, redact: true)
      field(:release_actor_id, :id)
      field(:release_url, :string)
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  def defaults, do: @defaults

  def create_form(actor, org, %{"name" => name, "slug" => slug, "type" => type} = attrs) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, name} <- form_name(name),
           {:ok, slug} <- form_slug(slug),
           true <- type in ["classic", "custom"],
           {:ok, content} <-
             validate(
               Map.merge(@defaults, %{
                 "form_type" => type,
                 "locale" => Map.get(attrs, "locale", "ru"),
                 "metrica_enabled" => false,
                 "branch_ids" => Map.get(attrs, "branch_ids", [])
               })
               |> then(fn content ->
                 if type == "custom",
                   do:
                     Map.merge(content, %{
                       "individual" => IndividualScenario.defaults(),
                       "conditional" => ConditionalPaths.defaults()
                     }),
                   else: content
               end)
             ),
           :ok <- validate_branches(org, content),
           {:ok, page} <-
             %Page{
               organization_id: org,
               name: name,
               slug: slug,
               default_path: is_nil(find_page(org, nil)),
               draft: content,
               draft_by: actor,
               draft_at: DateTime.utc_now()
             }
             |> change()
             |> unique_constraint(:slug, name: :publications_organization_id_slug_key)
             |> Repo.insert(),
           {:ok, _} <- Audit.record(actor, org, "publication.form_created", page.id) do
        {:ok, result(organization, page)}
      else
        false -> {:error, :invalid_publication}
        error -> error
      end
    end)
  end

  def create_form(_, _, _), do: {:error, :invalid_publication}

  def list_forms(actor, org) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization) do
        {:ok, Enum.map(pages(org), &result(organization, &1))}
      end
    end)
  end

  def published_links(actor, org) do
    OrganizationStorage.for_account_in_block(
      actor,
      org,
      :publication,
      :online_booking,
      fn context, member ->
        Repo.with_organization(context, fn ->
          organization = Repo.get!(Ritmica.Organizations.Organization, org)
          branch_ids = MapSet.new(Repo.all(select(Access.branches(member), [b], b.id)))
          address = ready_address(org)

          links =
            for page <- pages(org),
                organization.catalog_public and not is_nil(page.version_id),
                version = Repo.get!(Version, page.version_id),
                selected = visible_branches(version.content, branch_ids),
                member.role == :owner or selected != [] do
              %{
                id: page.id,
                name: page.name,
                version: version.id,
                number: version.number,
                draft_revision: version.draft_revision,
                content: version.content,
                url: current_url(organization, page, address),
                branch_ids: selected,
                branch_paths:
                  selected
                  |> Enum.map(fn branch_id ->
                    %{branch_id: branch_id, path: PublishedForm.branch_path(org, branch_id)}
                  end)
                  |> Enum.reject(&is_nil(&1.path))
              }
            end

          {:ok, links}
        end)
      end
    )
  end

  def branch_paths(actor, org) do
    OrganizationStorage.for_account(actor, org, :branch_settings, fn context, member ->
      Repo.with_organization(context, fn ->
        prefix = OrganizationStorage.prefix(context)
        branches = Repo.all(Access.branches(member), prefix: prefix)

        with :ok <-
               Enum.reduce_while(branches, :ok, fn branch, :ok ->
                 case SiteAddresses.ensure_branch_path(org, branch.id, branch.name) do
                   {:ok, _} -> {:cont, :ok}
                   error -> {:halt, error}
                 end
               end) do
          paths = Map.new(SiteAddresses.branch_paths_for_editing(org), &{&1.branch_id, &1})

          {:ok,
           Enum.map(branches, fn branch ->
             Map.merge(
               Map.take(branch, [:id, :name]),
               Map.merge(
                 Map.take(paths[branch.id], [:path, :first_published_at, :currently_published]),
                 %{url: SiteAddresses.branch_url(org, branch.id)}
               )
             )
           end)}
        end
      end)
    end)
  end

  def update_branch_path(actor, org, branch_id, path)
      when is_integer(branch_id) and is_binary(path) do
    OrganizationStorage.for_account_locked(
      actor,
      org,
      :edit_branch,
      "FOR UPDATE",
      fn context, member ->
        Repo.with_organization(context, fn ->
          prefix = OrganizationStorage.prefix(context)

          with {:ok, branch} <- Access.branch(member, branch_id, prefix: prefix),
               {:ok, _} <- SiteAddresses.ensure_branch_path(org, branch.id, branch.name),
               {:ok, path} <- SiteAddresses.update_branch_path(org, branch.id, path),
               {:ok, _} <-
                 Audit.record(actor, org, "branch.public_path_updated", branch.id, nil, nil,
                   prefix: prefix
                 ) do
            {:ok, %{branch_id: branch.id, path: path}}
          end
        end)
      end
    )
  end

  def update_branch_path(_, _, _, _), do: {:error, :invalid_branch_path}

  defp visible_branches(%{"branch_ids" => [_ | _] = ids}, allowed) do
    Enum.filter(ids, &MapSet.member?(allowed, &1))
  end

  defp visible_branches(_, allowed), do: MapSet.to_list(allowed)

  defp pages(org) do
    Repo.all(
      from(p in Page, where: p.organization_id == ^org and is_nil(p.archived_at), order_by: p.id)
    )
  end

  defp find_page(org, nil), do: Repo.get_by(Page, organization_id: org, default_path: true)
  defp find_page(org, id), do: Repo.get_by(Page, organization_id: org, id: id)

  defp get_page(org, id) do
    case find_page(org, id) do
      %Page{archived_at: nil} = page -> {:ok, page}
      _ -> {:error, :not_found}
    end
  end

  def save_draft(actor, org, attrs, revision \\ nil),
    do: save_draft(actor, org, nil, attrs, revision)

  def save_draft(actor, org, form_id, attrs, revision)
      when is_map(attrs) and (is_integer(revision) or is_nil(revision)) do
    manage(actor, org, fn organization ->
      with {:ok, page} <- draft_page(org, form_id) do
        save_page(actor, organization, page, attrs, revision)
      end
    end)
  end

  defp draft_page(org, nil) do
    case find_page(org, nil) do
      nil -> {:ok, %Page{organization_id: org}}
      %Page{archived_at: nil} = page -> {:ok, page}
      _ -> {:error, :not_found}
    end
  end

  defp draft_page(org, id), do: get_page(org, id)

  defp save_page(actor, organization, page, attrs, revision) do
    org = organization.id
    initial = page.draft || %{"form_type" => "classic", "paths" => ["service_first"]}
    content = @defaults |> Map.merge(initial) |> Map.merge(attrs) |> normalize_origins()

    with :ok <- online(organization),
         :ok <- expected(page, revision),
         {:ok, content} <- validate(content),
         content = Map.update!(content, "theme", &Ritmica.Customers.Phone.normalize_draft/1),
         :ok <- validate_branches(org, content),
         :ok <-
           Ritmica.Publication.Branding.validate(
             content["theme"],
             get_in(page.draft || %{}, ["theme"]) || %{}
           ),
         :ok <- Ritmica.Publication.Media.validate(page.id, content) do
      if content == page.draft do
        {:ok, result(organization, page)}
      else
        next = if is_nil(page.draft), do: 1, else: page.revision + 1

        with :ok <- Ritmica.Publication.Media.touch_references(page.id, page.draft, content),
             {:ok, page} <-
               Repo.insert_or_update(
                 change(page,
                   draft: content,
                   revision: next,
                   draft_by: actor,
                   draft_at: DateTime.utc_now(),
                   ready_revision: nil,
                   ready_by: nil,
                   ready_source: nil,
                   ready_reason: nil,
                   ready_at: nil
                 )
               ),
             {:ok, _} <- Audit.record(actor, org, "publication.draft_saved", page.id) do
          {:ok, result(organization, page)}
        end
      end
    end
  end

  def preview(actor, org, form_id \\ nil) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, page} <- get_page(org, form_id) do
        {:ok, result(organization, page)}
      end
    end)
  end

  def preview_catalog(actor, org) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization), do: Catalog.preview_catalog(org)
    end)
  end

  def preview_version(actor, org, version_id, form_id \\ nil) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, page} <- get_page(org, form_id),
           {:ok, version} <- get_version(page, version_id) do
        {:ok, version.content}
      end
    end)
  end

  @type review :: %{
          org: pos_integer(),
          form_id: pos_integer(),
          revision: non_neg_integer(),
          version_id: pos_integer() | nil,
          primary_form_id: pos_integer() | nil,
          address: String.t() | nil
        }

  @doc "Marks a reviewed draft ready and releases it atomically, including both audit events."
  @spec publish_reviewed(pos_integer(), pos_integer(), review(), String.t()) ::
          {:ok, %{version: pos_integer(), url: String.t()}} | {:error, term()}
  def publish_reviewed(actor, org, %{org: org} = review, key) do
    PublishReviewed.run(
      review,
      &do_mark_ready(actor, org, &1, &2, nil),
      &do_publish(actor, org, &1, &2, key, &3)
    )
  end

  def publish_reviewed(_, _, _, _), do: {:error, :publication_not_ready}

  def mark_ready(actor, org, revision, reason \\ nil),
    do: mark_ready(actor, org, nil, revision, reason)

  def mark_ready(actor, org, form_id, revision, reason),
    do: do_mark_ready(actor, org, form_id, revision, reason)

  defp do_mark_ready(actor, org, form_id, revision, reason) when is_integer(revision) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, page} <- get_page(org, form_id),
           :ok <- expected(page, revision),
           {:ok, _} <- release_content(page),
           :ok <- Ritmica.Publication.Media.validate(page.id, page.draft),
           :ok <- validate_release(organization, page.draft),
           {:ok, source} <- ready_source(actor, org, reason),
           {:ok, page} <-
             Repo.update(
               change(page,
                 ready_revision: revision,
                 ready_by: actor,
                 ready_source: source,
                 ready_reason: reason,
                 ready_at: DateTime.utc_now()
               ),
               log: false
             ),
           {:ok, _} <- Audit.record(actor, org, "publication.ready", page.id) do
        {:ok, result(organization, page)}
      end
    end)
  end

  def versions(actor, org, form_id \\ nil) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization) do
        case get_page(org, form_id) do
          {:ok, page} ->
            versions =
              Repo.all(
                from(v in Version,
                  where: v.form_id == ^page.id,
                  order_by: [desc: v.number],
                  select: map(v, [:id, :number, :inserted_at, :release_url, :release_actor_id])
                )
              )

            {:ok, %{current: page.version_id, versions: versions}}

          {:error, :not_found} when is_nil(form_id) ->
            {:ok, %{current: nil, versions: []}}

          error ->
            error
        end
      end
    end)
  end

  defp get_version(page, version_id),
    do: Access.found(Repo.get_by(Version, id: version_id, form_id: page.id))

  def publish(actor, org) do
    with {:ok, %{revision: revision}} <- preview(actor, org) do
      publish(actor, org, revision, "revision:#{revision}")
    end
  end

  def publish(actor, org, revision, key),
    do: publish(actor, org, nil, revision, key, :any)

  def publish(actor, org, form_id, revision, key, current \\ :any),
    do: do_publish(actor, org, form_id, revision, key, current)

  defp do_publish(actor, org, form_id, revision, key, current)
       when is_integer(revision) and is_binary(key) and byte_size(key) in 1..120 do
    if String.valid?(key) and not String.contains?(key, <<0>>) do
      manage(actor, org, fn organization ->
        with :ok <- online(organization),
             {:ok, page} <- get_page(org, form_id) do
          case Repo.get_by(Version,
                 form_id: page.id,
                 release_actor_id: actor,
                 release_key: key
               ) do
            %Version{draft_revision: ^revision} = version ->
              {:ok, %{version: version.id, url: version.release_url}}

            nil ->
              with :ok <- expected_release(organization, page, current),
                   do: release(actor, organization, page, revision, key)

            _ ->
              {:error, :idempotency_conflict}
          end
        end
      end)
    else
      {:error, :invalid_idempotency_key}
    end
  end

  defp do_publish(_, _, _, _, _, _), do: {:error, :invalid_input}

  defp expected_release(organization, page, {:reviewed, version, primary, url}) do
    with :ok <- expected_version(page, version) do
      if PublishedForm.primary_form_id(organization.id) == primary and
           ready_address(organization.id) == url,
         do: :ok,
         else: {:error, :stale_address}
    end
  end

  defp expected_release(_, page, current), do: expected_version(page, current)

  defp release(actor, organization, page, revision, key) do
    org = organization.id

    with :ok <- expected(page, revision),
         true <- page.ready_revision == revision,
         {:ok, content} <- release_content(page),
         :ok <- Ritmica.Publication.Media.validate(page.id, page.draft),
         :ok <- validate_release(organization, page.draft),
         {:ok, address} <- SiteAddresses.ready_url(org),
         url = PublishedForm.address_url(address, page),
         number =
           Repo.aggregate(from(v in Version, where: v.form_id == ^page.id), :max, :number) || 0,
         {:ok, version} <-
           Repo.insert(%Version{
             organization_id: org,
             form_id: page.id,
             number: number + 1,
             schema_version: page.schema_version,
             content: content,
             draft_revision: revision,
             release_actor_id: actor,
             release_key: key,
             release_url: url
           }) do
      activate(actor, organization, page, version)
    else
      false -> {:error, :publication_not_ready}
      error -> error
    end
  end

  defp release_content(page) do
    history = from(v in Version, where: v.form_id == ^page.id)

    cond do
      page.draft["form_type"] not in ~w(classic custom) ->
        if Repo.exists?(
             where(history, [v], fragment("? ->> 'legacy_booking_api' = 'true'", v.content))
           ) do
          {:error, :legacy_draft_needs_conversion}
        else
          {:ok, page.draft}
        end

      true ->
        previous =
          if page.version_id,
            do: Repo.get(Version, page.version_id),
            else: Repo.one(from(v in history, order_by: [desc: v.number], limit: 1))

        if previous && LegacyTransition.previous_api?(previous.content) &&
             LegacyTransition.same_api?(previous.content, page.draft),
           do: {:ok, Map.put(page.draft, "legacy_booking_api", true)},
           else: {:ok, page.draft}
    end
  end

  defp expected(%Page{draft: nil}, 0), do: :ok
  defp expected(_, nil), do: :ok
  defp expected(%Page{revision: revision}, revision), do: :ok
  defp expected(%Page{revision: revision}, _), do: {:error, {:stale, revision}}

  defp ready_source(actor, org, nil) do
    case Access.authorize(actor, org, :manage) do
      {:ok, _} -> {:ok, "owner"}
      _ -> {:error, :owner_approval_required}
    end
  end

  defp ready_source(actor, _, reason) when is_binary(reason) and byte_size(reason) in 1..2_000 do
    if Access.operator(actor) == :ok and String.valid?(reason) and
         not String.contains?(reason, <<0>>) and String.trim(reason) != "" do
      {:ok, "operator"}
    else
      {:error, :owner_approval_required}
    end
  end

  defp ready_source(_, _, _), do: {:error, :owner_approval_required}

  defp online(%{enabled_blocks: blocks}) do
    if :online_booking in blocks, do: :ok, else: {:error, :block_disabled}
  end

  defp result(organization, page) do
    address = ready_address(organization.id)
    primary_form_id = PublishedForm.primary_form_id(organization.id)

    %{
      id: page.id,
      slug: page.slug,
      name: page.name,
      default_path: page.default_path,
      primary: primary_form_id == page.id,
      primary_form_id: primary_form_id,
      address: address,
      version_id: page.version_id,
      content: page.draft,
      revision: page.revision,
      saved_at: page.draft_at,
      ready_revision: page.ready_revision,
      ready_by: page.ready_by,
      ready_at: page.ready_at,
      ready_source: page.ready_source,
      ready_reason: page.ready_reason,
      url: current_url(organization, page, address)
    }
  end

  defp ready_address(org) do
    case SiteAddresses.ready_url(org) do
      {:ok, url} -> url
      _ -> nil
    end
  end

  defp current_url(organization, page, nil),
    do: PublishedForm.permanent_url(organization.slug, page)

  defp current_url(_, page, address), do: PublishedForm.address_url(address, page)

  def rollback(actor, org, version_id), do: rollback(actor, org, nil, version_id)

  def rollback(actor, org, form_id, version_id, current \\ :any) when is_integer(version_id) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, _} <- SiteAddresses.ready_url(org),
           {:ok, page} <- get_page(org, form_id),
           :ok <- expected_version(page, current),
           {:ok, version} <- get_version(page, version_id),
           :ok <- Ritmica.Publication.Media.validate(page.id, version.content) do
        activate(actor, organization, page, version)
      end
    end)
  end

  def unpublish(actor, org, form_id \\ nil, current \\ :any) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, page} <- get_page(org, form_id),
           :ok <- expected_version(page, current),
           {:ok, _} <- Repo.update(change(page, version_id: nil)),
           :ok <- close_catalog_if_unpublished(actor, organization),
           :ok <- sync_branch_paths(organization),
           {:ok, _} <- Audit.record(actor, org, "publication.withdrawn", page.id) do
        {:ok, page.id}
      end
    end)
  end

  defp close_catalog_if_unpublished(actor, %{id: org}) do
    if Repo.exists?(
         from(p in Page,
           where: p.organization_id == ^org and is_nil(p.archived_at) and not is_nil(p.version_id)
         )
       ) do
      :ok
    else
      with {:ok, _} <- Organizations.set_form_visibility(actor, org, false), do: :ok
    end
  end

  def set_primary(actor, org, form_id) when is_integer(form_id) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, %{version_id: version}} when not is_nil(version) <- get_page(org, form_id),
           {:ok, _} <- update_primary_form(org, form_id),
           {:ok, _} <- Audit.record(actor, org, "publication.primary", form_id) do
        {:ok, form_id}
      else
        {:ok, _} -> {:error, :not_found}
        error -> error
      end
    end)
  end

  @doc "Inspects the live Legacy versions and records the expected state for an isolated transition."
  def plan_legacy_transition(actor, org) do
    with :ok <- Access.operator(actor) do
      manage(actor, org, fn organization ->
        with {:ok, plan, _} <- legacy_transition(organization), do: {:ok, plan}
      end)
    end
  end

  @doc "Releases compatible replacements only if the reviewed plan still describes this organization."
  def transition_legacy(actor, org, fingerprint) when is_binary(fingerprint) do
    with :ok <- Access.operator(actor) do
      manage(actor, org, fn organization ->
        with {:ok, plan, forms} <- legacy_transition(organization) do
          cond do
            forms == [] ->
              {:ok, []}

            fingerprint != plan.fingerprint ->
              {:error, {:stale_transition, plan}}

            Enum.any?(plan.forms, &(&1.blockers != [])) ->
              {:error, {:incompatible_transition, plan}}

            true ->
              Enum.reduce_while(forms, {:ok, []}, fn {page, source, target}, {:ok, released} ->
                case transition_version(actor, page, source, target) do
                  {:ok, result} -> {:cont, {:ok, [result | released]}}
                  error -> {:halt, error}
                end
              end)
              |> case do
                {:ok, released} -> {:ok, Enum.reverse(released)}
                error -> error
              end
          end
        end
      end)
    end
  end

  defp legacy_transition(organization) do
    org = organization.id

    with :ok <- online(organization),
         {:ok, catalog} <- Catalog.preview_catalog(org) do
      address = ready_address(org)
      primary = PublishedForm.primary_form_id(org)

      branch_paths =
        SiteAddresses.branch_paths_for(org) |> Enum.map(&{&1.branch_id, &1.path}) |> Enum.sort()

      inspected =
        for page <- pages(org),
            page.version_id,
            %Version{} = source <- [Repo.get!(Version, page.version_id)] do
          target = LegacyTransition.convert(source.content)
          changed = target != source.content

          blockers =
            if changed do
              LegacyTransition.compare(organization, catalog, source.content, target) ++
                transition_checks(organization, page, target, catalog, address)
            else
              []
            end

          offers = PublishedForm.catalog_for_content(org, catalog, target).offerings
          payment_policies = ConditionalPaths.policies(org, target, offers)
          preselection = PublishedForm.form_selection(org, offers, target, %{})

          entry = %{
            id: page.id,
            slug: page.slug,
            source_version: source.id,
            draft_revision: page.revision,
            source_type: source.content["form_type"] || "legacy",
            target_type: target["form_type"],
            kind: ConditionalPaths.kind(target),
            branch_ids: target["branch_ids"] || [],
            primary: page.id == primary,
            default_path: page.default_path,
            url: current_url(organization, page, address),
            preselection: preselection,
            prepayment: payment_policies,
            blockers: blockers
          }

          {entry, if(changed, do: {page, source, target})}
        end

      {entries, forms} = Enum.unzip(inspected)

      terms =
        {org, primary, address, branch_paths, entries, organization.catalog_public,
         catalog.offerings}

      fingerprint = :sha256 |> :crypto.hash(:erlang.term_to_binary(terms, [:deterministic]))

      plan = %{
        organization_id: org,
        primary_form_id: primary,
        address: address,
        branch_paths: branch_paths,
        forms: entries,
        fingerprint: Base.encode16(fingerprint, case: :lower)
      }

      {:ok, plan, Enum.reject(forms, &is_nil/1)}
    end
  end

  defp transition_checks(organization, page, target, catalog, address) do
    offers = PublishedForm.catalog_for_content(organization.id, catalog, target).offerings

    validations = [
      if(address, do: :ok, else: {:error, :address_not_ready}),
      validate(target),
      validate_branches(organization.id, target),
      Ritmica.Publication.Media.validate(page.id, target),
      validate_release(organization, target),
      PublishedForm.form_selection(organization.id, offers, target, %{})
    ]

    dispatch =
      for {branch_id, branch_offers} <- Enum.group_by(offers, & &1.branch.id),
          {:error, reason} <- [
            PublishedForm.form_selection(organization.id, branch_offers, target, %{
              "branch_id" => branch_id
            })
          ],
          do: {:invalid_branch_preselection, branch_id, reason}

    for({:error, reason} <- validations, do: reason) ++ dispatch
  end

  defp transition_version(actor, page, source, target) do
    number = Repo.aggregate(from(v in Version, where: v.form_id == ^page.id), :max, :number)

    with {:ok, version} <-
           Repo.insert(%Version{
             organization_id: page.organization_id,
             form_id: page.id,
             number: number + 1,
             schema_version: source.schema_version,
             content: Map.put(target, "legacy_booking_api", true),
             draft_revision: source.draft_revision,
             release_actor_id: actor,
             release_url: source.release_url
           }),
         {:ok, _} <- Repo.update(change(page, version_id: version.id)),
         {:ok, _} <-
           Audit.record(actor, page.organization_id, "publication.legacy_transition", version.id) do
      {:ok, %{id: page.id, before: source.id, after: version.id, type: target["form_type"]}}
    end
  end

  defp expected_version(_, :any), do: :ok
  defp expected_version(%Page{version_id: current}, current), do: :ok
  defp expected_version(%Page{version_id: current}, _), do: {:error, {:stale, current}}

  defdelegate limit_catalog(catalog, content), to: PublishedForm
  defdelegate current(org), to: PublishedForm
  defdelegate required?(org), to: PublishedForm
  defdelegate with_form(form, callback), to: PublishedForm
  defdelegate form(slug, mode, origin, preselection \\ %{}), to: PublishedForm
  defdelegate selection(org, offerings, raw), to: PublishedForm
  defdelegate allow_display(content, mode, origin), to: PublishedForm
  defdelegate return_to(slug, content, url), to: PublishedForm
  defdelegate permanent_path(slug), to: PublishedForm
  defdelegate permanent_url(slug), to: PublishedForm
  defdelegate base_url(), to: PublishedForm
  defdelegate subdomain_slug(host), to: PublishedForm
  defdelegate origin_of(url), to: PublishedForm
  defdelegate available_login_methods(org, content), to: PublishedForm

  defp manage(actor, org, fun) do
    callback = fn context ->
      Repo.with_organization(context, fn ->
        with {:ok, organization} <- Organizations.lock(org) do
          source = if Access.operator(actor) == :ok, do: :operator, else: :staff
          Audit.with_source(source, actor, fn -> fun.(organization) end)
        end
      end)
    end

    if Access.operator(actor) == :ok do
      OrganizationStorage.for_organization(org, callback)
    else
      OrganizationStorage.for_account(actor, org, :manage, fn context, _ -> callback.(context) end)
    end
  end

  defp activate(actor, organization, page, version) do
    org = organization.id
    primary_form_id = PublishedForm.primary_form_id(org) || page.id

    with {:ok, address} <- SiteAddresses.ready_url(org),
         {:ok, _} <- Organizations.set_form_visibility(actor, org, true),
         {:ok, _} <- Repo.update(change(page, version_id: version.id)),
         {:ok, _} <- update_primary_form(org, primary_form_id),
         :ok <- sync_branch_paths(organization),
         {:ok, _} <- Audit.record(actor, org, "publication.activated", version.id) do
      {:ok, %{version: version.id, url: PublishedForm.address_url(address, page)}}
    end
  end

  defp update_primary_form(organization_id, form_id) do
    if Repo.organization_prefix() == "public" do
      case Repo.get(Ritmica.Organizations.Organization, organization_id) do
        nil ->
          {:error, :not_found}

        organization ->
          Repo.update(change(organization, primary_form_id: form_id))
      end
    else
      {count, _} =
        Repo.update_all(
          from(r in "organization_routes",
            prefix: "platform",
            where: r.organization_id == ^organization_id
          ),
          set: [primary_form_id: form_id]
        )

      if count == 1, do: {:ok, form_id}, else: {:error, :not_found}
    end
  end

  defp sync_branch_paths(organization) do
    ids =
      pages(organization.id)
      |> Enum.flat_map(fn page ->
        with version_id when is_integer(version_id) <- page.version_id,
             %Version{} = version <- Repo.get(Version, version_id),
             {:ok, catalog} <- PublishedForm.catalog(organization, version.content) do
          Enum.map(catalog.offerings, & &1.branch.id)
        else
          _ -> []
        end
      end)
      |> Enum.uniq()

    SiteAddresses.sync_public_branch_paths(organization.id, ids)
  end

  defp validate_release(org, content) do
    with {:ok, catalog} <- Catalog.preview_catalog(org.id),
         offers = PublishedForm.limit_catalog(catalog, content).offerings,
         :ok <- ConditionalPaths.release(org, content, offers) do
      if ConditionalPaths.individual?(content) and IndividualScenario.active(content) do
        IndividualScenario.release(content, offers)
      else
        :ok
      end
    end
  end

  defp validate_branches(org, content) do
    ids = Map.get(content, "branch_ids", [])
    type = Map.get(content, "form_type")

    if type in [nil, "classic", "custom"] and is_list(ids) and
         Enum.all?(ids, &(is_integer(&1) and &1 in 1..9_223_372_036_854_775_807)) and
         Repo.aggregate(
           from(b in Branch, where: b.organization_id == ^org and b.id in ^ids),
           :count
         ) ==
           length(ids),
       do: :ok,
       else: {:error, :invalid_publication}
  end

  defp form_name(name) when is_binary(name) and byte_size(name) <= 480 do
    if String.valid?(name) and not String.contains?(name, <<0>>) do
      name = String.trim(name)

      if length(String.codepoints(name)) in 1..120,
        do: {:ok, name},
        else: {:error, :invalid_publication}
    else
      {:error, :invalid_publication}
    end
  end

  defp form_name(_), do: {:error, :invalid_publication}

  defp form_slug(slug) when is_binary(slug) and byte_size(slug) <= 63 do
    if slug != "form" and Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/, slug),
      do: {:ok, slug},
      else: {:error, :invalid_publication}
  end

  defp form_slug(_), do: {:error, :invalid_publication}

  defp validate(%{"origins" => origins, "paths" => paths, "blocks" => blocks} = content)
       when is_list(origins) and is_list(paths) and is_map(blocks) do
    valid_origins =
      Enum.all?(origins, &(is_binary(&1) and PublishedForm.safe_url?(&1) and origin_of(&1) == &1))

    if Map.keys(content) --
         (Map.keys(@defaults) ++ ~w(form_type branch_ids individual conditional metrica_enabled)) ==
         [] and
         content["locale"] in ~w(ru en) and content["metrica_enabled"] in [nil, true, false] and
         ConditionalPaths.valid?(content["conditional"]) and
         IndividualScenario.valid?(content["individual"]) and valid_origins and
         paths != [] and paths -- @paths == [] and Map.keys(blocks) -- @blocks == [] and
         Enum.all?(Map.values(blocks), &is_map/1) and is_map(content["theme"]) and
         is_list(content["fields"]) and Enum.all?(content["fields"], &is_map/1) and
         is_list(content["consents"]) and valid_consents?(content["consents"]) and
         Enum.all?(
           ~w(branding contact_required telegram email_login vk call sms analytics_enabled),
           &is_boolean(content[&1])
         ) do
      case Jason.encode(content) do
        {:ok, json} when byte_size(json) <= 32_768 -> {:ok, Jason.decode!(json)}
        _ -> {:error, :invalid_publication}
      end
    else
      {:error, :invalid_publication}
    end
  end

  defp validate(_), do: {:error, :invalid_publication}

  defp normalize_origins(%{"origins" => origins} = content) when is_list(origins),
    do:
      Map.put(
        content,
        "origins",
        origins |> Enum.map(&PublishedForm.normalize_origin/1) |> Enum.uniq()
      )

  defp normalize_origins(content), do: content

  defp valid_consents?(definitions) do
    Enum.all?(definitions, fn
      %{"purpose" => purpose, "version" => version, "required" => required} ->
        is_binary(purpose) and byte_size(purpose) in 1..80 and is_binary(version) and
          byte_size(version) in 1..80 and is_boolean(required) and
          (purpose not in ~w(analytics marketing) or not required)

      _ ->
        false
    end) and
      length(definitions) == length(Enum.uniq_by(definitions, & &1["purpose"]))
  end

  def staff_photo(form, params) do
    with_form(form, fn org, _, content ->
      with {:ok, catalog} <- PublishedForm.catalog(org, content),
           do: catalog_photo(org.id, catalog, params)
    end)
  end

  defp catalog_photo(org, catalog, params) do
    with {:ok, id} when id > 0 <- Ecto.Type.cast(:id, params["id"]),
         {:ok, branch} when branch > 0 <- Ecto.Type.cast(:id, params["branch_id"]),
         true <- Enum.any?(catalog.offerings, &(&1.performer.id == id and &1.branch.id == branch)) do
      Ritmica.Media.client_photo(org, id)
    else
      _ -> {:error, :not_found}
    end
  end

  def preview_context(actor, org, form, params, role) do
    with_preview(actor, org, form, params, role, fn organization, page, content, catalog ->
      {:ok, {organization, page, content, catalog}}
    end)
  end

  def preview_photo(actor, org, form, params, role) do
    with_preview(actor, org, form, params, role, fn organization, _, _, catalog ->
      catalog_photo(organization.id, catalog, params)
    end)
  end

  defp with_preview(actor, org, form, params, role, fun) do
    with :ok <- preview_editor(actor, org, role),
         do: load_preview(actor, org, form, params, role, fun)
  end

  defp load_preview(actor, org, form, params, role, fun) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, source} <- get_page(org, form),
           page = result(organization, source),
           {:ok, content} <- snapshot(actor, org, source, params, role),
           {:ok, content} <- target(content, params["target"]),
           {:ok, catalog} <- Catalog.preview_catalog(org) do
        fun.(
          organization,
          page,
          content,
          PublishedForm.catalog_for_content(org, catalog, content)
        )
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp target(content, nil), do: {:ok, content}
  defp target(content, key), do: IndividualScenario.scope_link(content, key)

  defp snapshot(actor, org, page, %{"live" => token}, role) do
    Ritmica.Publication.EditorPreview.fetch(token, {actor, org, page.id, role})
  end

  defp snapshot(_, _, page, %{"version" => version}, _) do
    with {id, ""} when id in 1..9_223_372_036_854_775_807 <-
           is_binary(version) && Integer.parse(version),
         {:ok, stored} <- get_version(page, id),
         do: {:ok, stored.content}
  end

  defp snapshot(_, _, page, params, _) do
    if params["revision"] in [nil, to_string(page.revision)] and is_map(page.draft),
      do: {:ok, page.draft},
      else: {:error, :not_found}
  end

  defdelegate put_preview(scope, content), to: Ritmica.Publication.EditorPreview, as: :put
  defdelegate clear_preview(), to: Ritmica.Publication.EditorPreview, as: :clear

  defdelegate issue_funnel_token(form, link_key, params),
    to: Ritmica.Publication.Funnel,
    as: :issue

  defdelegate ingest_funnel(ref, params), to: Ritmica.Publication.Funnel, as: :ingest
  defdelegate funnel_report(actor, org, form_id), to: Ritmica.Publication.Funnel, as: :report

  defdelegate upload_media(actor, org, form, kind, data),
    to: Ritmica.Publication.Media,
    as: :upload

  def private_variant(actor, org, form, asset, size, role) do
    with :ok <- preview_editor(actor, org, role),
         do: Ritmica.Publication.Media.private_variant(actor, org, form, asset, size)
  end

  defp preview_editor(actor, _, :operator), do: Access.operator(actor)

  defp preview_editor(actor, org, :staff) do
    case Access.authorize(actor, org, :manage) do
      {:ok, %{role: :owner}} -> :ok
      _ -> {:error, :not_found}
    end
  end

  defdelegate public_variant(org, form, id, variant),
    to: Ritmica.Publication.Media,
    as: :public_variant

  defdelegate published_catalog(org, content), to: Ritmica.Publication.PublishedForm, as: :catalog

  defdelegate booking_locations(slug),
    to: Ritmica.Publication.PublishedForm,
    as: :booking_locations

  defdelegate session_rows(org, branch, first, last, offers, now, show_phone?),
    to: Ritmica.Publication.ConditionalPaths,
    as: :session_rows

  defdelegate form_selection(org, offerings, content, raw), to: PublishedForm

  defdelegate booking_branches(org, content, offers), to: ConditionalPaths
  defdelegate prepayment_policies(org, content, offers), to: ConditionalPaths, as: :policies
  defdelegate check_release(org, content, offers), to: ConditionalPaths, as: :release
end
