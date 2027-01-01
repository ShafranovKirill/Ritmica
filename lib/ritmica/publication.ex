defmodule Ritmica.Publication do
  @moduledoc "Versioned public form and template content. Staff commands use trusted account IDs."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{
    Access,
    Audit,
    Catalog,
    Media,
    OrganizationStorage,
    Organizations,
    Repo,
    SiteAddresses
  }

  alias Ritmica.Publication.Sources.Branch

  alias Ritmica.Publication.{
    ConditionalPaths,
    Draft,
    Versions,
    Release,
    IndividualScenario,
    LegacyTransition,
    PublishedForm,
    PublishReviewed
  }

  def review_organization(actor, org) do
    with {:ok, member} <- Access.authorize(actor, org, :manage),
         {:ok, organization} <- Access.found(Organizations.publication_company(org)) do
      {:ok, member, organization}
    end
  end

  def editor_organization(actor, org) do
    with {:ok, member} <- Access.authorize(actor, org, :publication),
         {:ok, organization} <- Access.found(Organizations.publication_company(org)) do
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

  alias Ritmica.Publication.{Page, Version}
  import Ritmica.Publication.EditorScope, only: [find_page: 2, get_page: 2, online: 1, manage: 3]

  def defaults, do: Draft.defaults()
  defdelegate location_page(actor, org, id), to: Ritmica.Publication.LocationPage, as: :read

  @doc "Reads the authorized branch and its published individual offers for a staff check."
  defdelegate with_location_booking_check(actor, org, id, callback),
    to: Ritmica.Publication.LocationPage,
    as: :with_booking_check

  defdelegate location_for_form(actor, org, form),
    to: Ritmica.Publication.LocationPage,
    as: :resolve

  defdelegate save_location_page(actor, org, id, stamp, values),
    to: Ritmica.Publication.LocationPage,
    as: :save

  defdelegate save_location_page(actor, org, id, stamp, values, pending),
    to: Ritmica.Publication.LocationPage,
    as: :save

  defdelegate configure_location(draft, values),
    to: Ritmica.Publication.LocationPage,
    as: :configure

  def location_asset(actor, org, token, id, size) do
    preview = Ritmica.Publication.LocationPage.preview(actor, org, token)
    Ritmica.Publication.Media.preview_asset(actor, org, preview, id, size)
  end

  defdelegate prepare_cover(bytes, frame), to: Ritmica.Publication.Media

  def create_form(actor, org, %{"name" => name, "slug" => slug, "type" => type} = attrs) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           true <- not converted_workspace?(pages(org)),
           {:ok, name} <- form_name(name),
           {:ok, slug} <- form_slug(slug),
           true <- type in ["classic", "custom"],
           {:ok, content} <-
             Draft.validate(
               Map.merge(Draft.defaults(), %{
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
        forms =
          pages(org) |> Ritmica.Publication.Relations.rows(:editor_forms, {:company, org}, :form)

        converted = converted_workspace?(forms)

        address = ready_address(org)
        primary = PublishedForm.primary_form_id(org)

        {:ok,
         Enum.map(
           forms,
           &Map.put(result(organization, &1, address, primary), :converted_workspace, converted)
         )}
      end
    end)
  end

  defp converted_workspace?([]), do: false

  defp converted_workspace?(forms) do
    active = for page <- forms, page.version_id, do: page.version_id
    withdrawn = for page <- forms, is_nil(page.version_id), do: page.id

    converted =
      Repo.all(
        from(v in Version,
          where: v.id in ^active or v.form_id in ^withdrawn,
          distinct: v.form_id,
          order_by: [asc: v.form_id, desc: v.number],
          select: fragment("? ->> 'booking_page'", v.content)
        )
      )

    length(converted) == length(forms) and Enum.all?(converted, &(&1 == "true"))
  end

  def published_links(actor, org) do
    Ritmica.Access.for_account_in_block(
      actor,
      org,
      :publication,
      :online_booking,
      fn context, member ->
        Repo.with_organization(context, fn ->
          organization = Organizations.publication_company(org)
          branch_ids = MapSet.new(Repo.all(select(Access.branches(member), [b], b.id)))
          address = ready_address(org)

          forms =
            for page <- pages(org),
                organization.catalog_public and not is_nil(page.version_id),
                do: page

          ids = Enum.map(forms, & &1.version_id)

          versions =
            Map.new(
              Repo.all(from(v in Version, where: v.organization_id == ^org and v.id in ^ids)),
              &{{&1.form_id, &1.id}, &1}
            )

          paths =
            Map.new(SiteAddresses.branch_paths_for_editing(org), &{&1.branch_id, "/" <> &1.path})

          links =
            for page <- forms,
                version = Map.fetch!(versions, {page.id, page.version_id}),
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
                    %{branch_id: branch_id, path: paths[branch_id]}
                  end)
                  |> Enum.reject(&is_nil(&1.path))
              }
            end

          for link <- links do
            Ritmica.Publication.Relations.rows(
              link.branch_ids,
              :form_locations,
              {:form, link.id},
              :location,
              &Function.identity/1
            )
          end

          {:ok, links}
        end)
      end
    )
  end

  def branch_paths(actor, org) do
    Ritmica.Access.for_account(actor, org, :branch_settings, fn context, member ->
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
    Ritmica.Access.for_account_locked(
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

  # Only LocationPage creates a guest contract. The legacy editor cannot switch it.
  defp save_page(_, _, _, %{"guest_only" => _}, _), do: {:error, :invalid_publication}

  defp save_page(actor, organization, page, attrs, revision) do
    org = organization.id
    initial = page.draft || %{"form_type" => "classic", "paths" => ["service_first"]}

    content =
      Draft.defaults() |> Map.merge(initial) |> Map.merge(attrs) |> Draft.normalize_origins()

    with :ok <- online(organization),
         :ok <- expected(page, revision),
         {:ok, content} <- Draft.validate(content),
         content = Map.update!(content, "theme", &Ritmica.Phone.normalize_draft/1),
         :ok <- validate_branches(org, content),
         :ok <-
           Ritmica.Publication.Branding.validate(
             content["theme"],
             get_in(page.draft || %{}, ["theme"]) || %{}
           ),
         :ok <- Ritmica.Publication.Media.validate(page.id, content),
         {:ok, saved} <- Draft.persist(actor, page, content) do
      {:ok, result(organization, saved)}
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
           {:ok, version} <- Versions.get_version(page, version_id) do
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
           {:ok, _} <- Release.prepare(organization, page),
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
            {:ok, %{current: page.version_id, versions: Versions.list(page)}}

          {:error, :not_found} when is_nil(form_id) ->
            {:ok, %{current: nil, versions: []}}

          error ->
            error
        end
      end
    end)
  end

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
         {:ok, content} <- Release.prepare(organization, page),
         {:ok, address} <- SiteAddresses.ready_url(org),
         url = PublishedForm.address_url(address, page),
         {:ok, version} <- Versions.insert(actor, page, revision, key, url, content) do
      activate(actor, organization, page, version)
    else
      false -> {:error, :publication_not_ready}
      error -> error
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

  defp result(organization, page) do
    Ritmica.Publication.Relations.rows([page], :editor_forms, {:company, organization.id}, :form)

    result(
      organization,
      page,
      ready_address(organization.id),
      PublishedForm.primary_form_id(organization.id)
    )
  end

  defp result(organization, page, address, primary_form_id) do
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
           {:ok, version} <- Versions.get_version(page, version_id),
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

  @doc "Switch one reviewed publication without writing the editor's draft."
  def switch_booking_page(actor, org, id, fingerprint)
      when is_integer(id) and is_binary(fingerprint) do
    with :ok <- Access.operator(actor) do
      manage(actor, org, fn organization ->
        with {:ok, plan, _} <- legacy_transition(organization),
             {:ok, page} <- get_page(org, id),
             entry when not is_nil(entry) <- Enum.find(plan.forms, &(&1.id == id)) do
          cond do
            entry.booking_page ->
              {:ok, %{version: page.version_id, url: entry.url}}

            plan.fingerprint != fingerprint ->
              {:error, :stale_transition}

            entry.page_blockers != [] ->
              {:error, {:blocked, entry.page_blockers}}

            true ->
              source = Repo.get!(Version, page.version_id)
              content = Map.put(source.content, "booking_page", true)

              with :ok <- Ritmica.Publication.Media.validate(id, content),
                   :ok <- Release.validate_release(organization, content),
                   {:ok, version} <-
                     Versions.insert(
                       actor,
                       page,
                       source.draft_revision,
                       nil,
                       source.release_url,
                       content
                     ) do
                activate(actor, organization, page, version)
              end
          end
        else
          nil -> {:error, :not_found}
          error -> error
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
          target = Ritmica.Publication.DraftUpgrade.convert(source.content)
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

          locations =
            case target["branch_ids"] do
              [_ | _] = ids -> ids
              _ -> offers |> Enum.map(& &1.branch.id) |> Enum.uniq() |> Enum.sort()
            end

          entry = %{
            id: page.id,
            slug: page.slug,
            source_version: source.id,
            booking_page: source.content["booking_page"] == true,
            page_blockers: LegacyTransition.page_blockers(source.content),
            page_drafts:
              for(
                branch <- locations,
                do: %{branch_id: branch, content: Map.put(target, "branch_ids", [branch])}
              ),
            source_url: source.release_url,
            permanent_path: PublishedForm.permanent_path(organization.slug, page),
            widget_origins: source.content["origins"],
            booking_links: get_in(source.content, ["individual", "links"]) || %{},
            source_scope:
              Map.take(source.content, ~w(branch_ids paths conditional address_visible)),
            individual_scope:
              Map.drop(source.content["individual"] || %{}, ~w(links branch_locations)),
            source_kind: ConditionalPaths.kind(source.content),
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
      Draft.validate(target),
      validate_branches(organization.id, target),
      Ritmica.Publication.Media.validate(page.id, target),
      Release.validate_release(organization, target),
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
  defdelegate form_reference(form), to: PublishedForm, as: :reference
  defdelegate with_version(form, fun), to: PublishedForm
  defdelegate booking_journey(attrs, page, version), to: Ritmica.Publication.Funnel
  defdelegate scenario_catalog(org, slug), to: Ritmica.Publication.PublicCache, as: :catalog
  defdelegate with_form(form, callback), to: PublishedForm
  defdelegate form(slug, mode, origin, preselection \\ %{}), to: PublishedForm
  defdelegate selection(org, offerings, raw), to: PublishedForm
  defdelegate allow_display(content, mode, origin), to: PublishedForm
  defdelegate booking_kind(content), to: Ritmica.Publication.BookingOptions, as: :kind
  defdelegate return_to(slug, content, url), to: PublishedForm
  defdelegate permanent_path(slug), to: PublishedForm
  defdelegate permanent_url(slug), to: PublishedForm
  defdelegate base_url(), to: PublishedForm

  def subdomain_slug(host) when is_binary(host),
    do: Ritmica.SiteAddresses.resolve(String.downcase(host), true)

  defdelegate origin_of(url), to: Ritmica.Publication.FormOrigin
  defdelegate available_login_methods(org, content), to: PublishedForm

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
      Organizations.set_primary_form(organization_id, form_id)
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
          case version.content do
            %{"booking_page" => true, "branch_ids" => [id]} -> [id]
            _ -> Enum.map(catalog.offerings, & &1.branch.id)
          end
        else
          _ -> []
        end
      end)
      |> Enum.uniq()

    SiteAddresses.sync_public_branch_paths(organization.id, ids)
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
      Ritmica.Publication.Relations.rows(
        [%{id: id}],
        :gallery_staff,
        {:location, branch},
        :performer
      )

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

  def gallery_photo_source(form, params) do
    with_form(form, fn org, _, content ->
      result =
        with {:ok, catalog} <- PublishedForm.catalog(org, content),
             do: gallery_photo_in_form(org, content, catalog, params)

      {:ok, {content["origins"], result}}
    end)
  end

  def preview_gallery_photo(actor, org, form, params, role) do
    with_preview(actor, org, form, params, role, fn organization, _, content, catalog ->
      gallery_photo_in_form(organization, content, catalog, params)
    end)
  end

  defp gallery_photo_in_form(org, content, catalog, params) do
    profile_allowed? = Ritmica.Publication.BookingCatalog.profile_allowed?(org.mode, content)
    Ritmica.Publication.GalleryPhoto.source(org.id, catalog, params, profile_allowed?)
  end

  def legacy_gallery_photo(slug, params) do
    PublishedForm.legacy_catalog(slug, fn org, catalog ->
      Ritmica.Publication.GalleryPhoto.source(org.id, catalog, params)
    end)
  end

  defdelegate render_gallery_photo(source), to: Ritmica.Publication.GalleryPhoto, as: :finish

  def map_preview(form, params) do
    map_preview_bytes(fn ->
      with_form(form, fn org, _, content ->
        with {:ok, catalog} <- PublishedForm.catalog(org, content),
             do: catalog_map_preview(org.id, catalog, params)
      end)
    end)
  end

  def preview_map(actor, org, form, params, role) do
    map_preview_bytes(fn ->
      with_preview(actor, org, form, params, role, fn organization, _, _, catalog ->
        catalog_map_preview(organization.id, catalog, params)
      end)
    end)
  end

  defp map_preview_bytes(authorize) do
    case authorize.() do
      {:ok, {:stored_webp, ref}} = authorized ->
        with {:ok, bytes} <- Media.read_map_preview(ref),
             ^authorized <- authorize.() do
          {:ok, {:webp, bytes}}
        else
          _ -> {:error, :not_found}
        end

      result ->
        result
    end
  end

  defp catalog_map_preview(org, catalog, %{"branch_id" => raw_id}) do
    with {:ok, id} when id in 1..9_223_372_036_854_775_807 <- Ecto.Type.cast(:id, raw_id),
         %{branch: %{map_point: %{"confirmed" => true} = point, has_map_preview: true}} <-
           Enum.find(catalog.offerings, &(&1.branch.id == id)) do
      Ritmica.Organizations.public_map_preview(org, id, point)
    else
      _ -> {:error, :not_found}
    end
  end

  defp catalog_map_preview(_, _, _), do: {:error, :not_found}

  defp with_preview(actor, org, form, params, role, fun) do
    with :ok <- preview_editor(actor, org, role),
         do: load_preview(actor, org, form, params, role, fun)
  end

  defp load_preview(actor, org, "location-" <> token = path, _, :staff, fun) do
    with {:ok, {_, revision, content, _}} <-
           Ritmica.Publication.LocationPage.preview(actor, org, token) do
      manage(actor, org, fn organization ->
        with :ok <- online(organization),
             {:ok, catalog} <- Ritmica.Publication.PublicCache.preview_catalog(org) do
          fun.(
            organization,
            %{id: path, revision: revision},
            content,
            PublishedForm.catalog_for_content(org, catalog, content)
          )
        end
      end)
    end
  end

  defp load_preview(actor, org, form, params, role, fun) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, source} <- get_page(org, form),
           page = result(organization, source),
           {:ok, content} <- snapshot(actor, org, source, params, role),
           {:ok, content} <- target(content, params["target"]),
           {:ok, catalog} <- Ritmica.Publication.PublicCache.preview_catalog(org) do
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
         {:ok, stored} <- Versions.get_version(page, id),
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

  defdelegate upload_cover(actor, org, form, bytes, crop),
    to: Ritmica.Publication.Media,
    as: :cover

  defdelegate cover_original(actor, org, form, id), to: Ritmica.Publication.Media, as: :original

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

  defdelegate legacy_catalog(slug), to: PublishedForm
  defdelegate published_catalog(org, content), to: Ritmica.Publication.PublishedForm, as: :catalog

  defdelegate unavailable_location(slug, path), to: PublishedForm

  defdelegate booking_locations(slug),
    to: Ritmica.Publication.PublishedForm,
    as: :booking_locations

  defdelegate session_rows(org, branch, first, last, offers, now, show_phone?),
    to: Ritmica.Publication.ConditionalPaths,
    as: :session_rows

  defdelegate preview_form(org, page, content, catalog, raw), to: PublishedForm
  defdelegate form_selection(org, offerings, content, raw), to: PublishedForm

  defdelegate booking_branches(org, content, offers), to: ConditionalPaths
  defdelegate prepayment_policies(org, content, offers), to: ConditionalPaths, as: :policies
  defdelegate check_release(org, content, offers), to: ConditionalPaths, as: :release
end
