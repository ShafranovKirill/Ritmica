defmodule Ritmica.Organizations.BranchSetup do
  @moduledoc false
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.Access
  alias Ritmica.Audit
  alias Ritmica.Repo
  alias Ritmica.OrganizationStorage
  alias Ritmica.SiteAddresses
  alias Ritmica.Spaces
  alias Ritmica.Organizations.{Directory, MapPreviewJob}

  def get_branch(actor, organization_id, branch_id, action \\ :member)
      when action in [:member, :branch_settings] do
    Ritmica.Access.for_account(actor, organization_id, action, fn context, membership ->
      branch_profile(membership, branch_id)
      |> Repo.one(prefix: OrganizationStorage.prefix(context))
      |> Access.found()
    end)
  end

  def create_branch(actor, organization_id, attrs) do
    Ritmica.Access.for_account(actor, organization_id, :manage_branches, fn context, _ ->
      Repo.with_organization(context, fn -> insert_branch(actor, organization_id, attrs) end)
    end)
  end

  def create_branch_for_operator(actor, organization_id, attrs) do
    Access.run_operator(actor, fn ->
      OrganizationStorage.for_organization(organization_id, fn context ->
        with {:ok, _} <- Access.lock_organization(organization_id),
             do:
               Repo.with_organization(context, fn ->
                 insert_branch(actor, organization_id, attrs)
               end)
      end)
    end)
  end

  defp insert_branch(actor, organization_id, attrs) do
    with {:ok, organization} <- Access.lock_organization(organization_id),
         {:ok, key} <- branch_creation_key(attrs) do
      hash =
        if key,
          do:
            Directory.fingerprint(
              Map.drop(attrs, [:creation_key, "creation_key", :map_preview, "map_preview"])
            )

      case Directory.branch_with_creation_key(organization_id, key) do
        %{spaces_creation_fingerprint: ^hash} = branch -> {:ok, branch}
        %{} -> {:error, :idempotency_conflict}
        nil -> create_branch_record(actor, organization, attrs, key, hash)
      end
    end
  end

  defp create_branch_record(actor, organization, attrs, key, hash) do
    org = organization.id
    first? = not Directory.any_branch?(org)

    with :ok <- branch_setup_allowed(organization, first?),
         {:ok, branch} <-
           Repo.insert(
             Directory.new_branch(attrs, organization_id: org, default: first?)
             |> require_branch_address(organization)
             |> put_change(:spaces_creation_key, key)
             |> put_change(:spaces_creation_fingerprint, hash)
           ),
         :ok <- verify_created(org, branch),
         :ok <- save_map_preview(branch, nil, map_preview(branch.map_point, attrs)),
         :ok <- Ritmica.Catalog.inherit_branch(branch),
         :ok <- Spaces.put_settings(actor, branch, space_drafts(attrs), new_branch: true),
         {:ok, _} <- SiteAddresses.ensure_branch_path(org, branch.id, branch.name),
         {:ok, _} <- Audit.record(actor, org, "branch.created", branch.id) do
      {:ok, branch}
    end
  end

  defp verify_created(org, branch) do
    if Ritmica.RelationRead.enabled?(:d) do
      q = %{key: {:setup, :created_location}, scope: :company}

      Ritmica.RelationRead.exists(
        Ritmica.Setup.RelationDirectory,
        q,
        {:company, org},
        {:location, branch.id},
        branch.organization_id == org
      )
    else
      :ok
    end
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
    if Directory.managed?(org),
      do: Ecto.Changeset.validate_required(changeset, :address),
      else: changeset
  end

  defp require_branch_address(changeset, _), do: changeset

  defp branch_setup_allowed(org, first?) do
    case Repo.one(
           from(p in Ritmica.Organizations.OwnerLinks,
             where: p.organization_id == ^org.id,
             select: %{setup_step: p.setup_step}
           ),
           prefix: "public"
         ) do
      %{setup_step: :profile} ->
        {:error, :setup_incomplete}

      %{setup_step: :complete} when org.mode == :master and not first? ->
        {:error, :mode_restricted}

      _ ->
        :ok
    end
  end

  def update_branch(actor, organization_id, branch_id, attrs) do
    Ritmica.Access.for_account(actor, organization_id, :branch_settings, fn context, membership ->
      prefix = OrganizationStorage.prefix(context)

      query =
        from(b in branch_profile(membership, branch_id),
          lock: fragment("FOR NO KEY UPDATE OF ?", b)
        )

      with {:ok, branch} <- Access.found(Repo.one(query, prefix: prefix)),
           {:ok, changeset} <-
             portfolio(update_changeset(branch, attrs), membership, attrs, prefix),
           preview = map_preview(get_field(changeset, :map_point), attrs),
           {:ok, branch} <- Repo.update(touch_for_preview(changeset, preview)),
           :ok <- save_map_preview(branch, changeset.data.map_point, preview),
           :ok <-
             Repo.with_organization(context, fn ->
               Spaces.put_settings(actor, branch, space_drafts(attrs))
             end),
           :ok <- update_profile_path(actor, branch, attrs, prefix),
           :ok <- invalidate_calendar(changeset, branch),
           {:ok, _} <-
             Audit.record(actor, organization_id, "branch.updated", branch.id, nil, nil,
               prefix: prefix
             ) do
        {:ok, branch}
      end
    end)
  end

  defp map_preview(%{"confirmed" => true}, attrs),
    do: Ritmica.Media.decode_map_preview(attrs[:map_preview] || attrs["map_preview"])

  defp map_preview(_, _), do: nil

  defp save_map_preview(branch, previous, preview) do
    version =
      if is_binary(preview) and Ritmica.Media.map_preview_storage_configured?(),
        do: Ecto.UUID.generate()

    with {:ok, old_version} <- Directory.save_map_preview(branch, previous, preview, version),
         :ok <- MapPreviewJob.enqueue("upload", branch, version),
         do: MapPreviewJob.enqueue("delete", branch, old_version)
  end

  defp touch_for_preview(changeset, preview) when is_binary(preview),
    do: force_change(changeset, :updated_at, DateTime.utc_now())

  defp touch_for_preview(changeset, _), do: changeset

  defp portfolio(cs, member, attrs, prefix) do
    case attrs[:works] || attrs["works"] do
      nil ->
        {:ok, cs}

      edits when member.role == :owner and is_map(edits) ->
        branch = cs.data

        ids =
          Repo.all(
            from(a in "performer_branches",
              where:
                a.organization_id == ^branch.organization_id and a.branch_id == ^branch.id and
                  a.active == true,
              select: a.performer_id
            ),
            prefix: prefix
          )

        allowed = ["location" | Enum.map(ids, &to_string/1)]

        shares =
          if is_list(edits["location"]),
            do: for(%{"from" => id} <- edits["location"], do: id),
            else: []

        if Map.keys(edits) -- allowed == [] and Enum.all?(shares, &(&1 in allowed)) do
          {:ok, Ritmica.Catalog.Gallery.portfolio(cs, edits)}
        else
          {:error, :forbidden}
        end

      _ ->
        {:error, :forbidden}
    end
  end

  # Editing only the space directory must not depend on unrelated profile fields.
  defp update_changeset(branch, attrs)
       when map_size(attrs) == 1 and (is_map_key(attrs, :spaces) or is_map_key(attrs, "spaces")),
       do: change(branch)

  defp update_changeset(branch, attrs) do
    Directory.change_branch(branch, attrs)
    |> require_branch_address(Directory.company!(branch.organization_id))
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
    from(b in Directory.scoped_branches(membership),
      where: b.id == ^branch_id,
      left_join: mp in "branch_map_previews",
      on:
        mp.branch_id == b.id and
          mp.point == fragment("nullif(to_jsonb(?) -> 'map_point', 'null'::jsonb) - 'source'", b) and
          fragment("? ->> 'address' = ?", mp.point, b.address),
      select_merge: %{
        booking_visible:
          fragment("coalesce((to_jsonb(?) ->> 'booking_visible')::boolean,true)", b),
        map_point: fragment("to_jsonb(?) -> 'map_point'", b),
        has_map_preview: not is_nil(mp.branch_id),
        can_edit_works: type(^(membership.role == :owner), :boolean),
        works:
          fragment(
            "CASE WHEN ? THEN to_jsonb(?) -> 'works' END",
            type(^(membership.role == :owner), :boolean),
            b
          ),
        media: fragment("coalesce(to_jsonb(?) -> 'media','[]'::jsonb)", b),
        landmarks: fragment("to_jsonb(?) ->> 'landmarks'", b),
        directions: fragment("to_jsonb(?) ->> 'directions'", b),
        map_url: fragment("to_jsonb(?) ->> 'map_url'", b),
        instagram_url: b.instagram_url,
        vk_url: b.vk_url,
        telegram_url: b.telegram_url,
        yandex_url: b.yandex_url,
        logo_data: b.logo_data,
        description: b.description,
        translations: b.translations,
        opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)
      }
    )
  end

  defp branch_profile(membership, _),
    do: from(b in Directory.scoped_branches(membership), where: false)

  defp invalidate_calendar(changeset, branch) do
    if Enum.any?([:time_zone, :opening_hours], &Ecto.Changeset.changed?(changeset, &1)),
      do: Ritmica.Scheduling.invalidate_branch(branch),
      else: :ok
  end
end
