defmodule Ritmica.Organizations.Directory do
  @moduledoc "Location records and schedule access within the caller's organization route."
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Organizations.{Branch, Organization}

  defdelegate block_keys(), to: Organization
  defdelegate normalize_slug(slug), to: Organization
  defdelegate change_branch(branch, attrs), to: Branch, as: :changeset

  def new_branch(attrs, fields), do: Branch.changeset(struct!(Branch, fields), attrs)
  def company!(id), do: Repo.get!(Organization, id)

  def booking_company!(id),
    do:
      Repo.get!(
        from(o in Organization,
          select_merge: %{translations: o.translations, booking_english: o.booking_english}
        ),
        id
      )

  def default_branch!(org, opts),
    do: Repo.get_by!(Branch, [organization_id: org, default: true], opts)

  def lock_default(org),
    do:
      Repo.one(
        from(b in Branch,
          where: b.organization_id == ^org and b.default,
          select_merge: %{
            instagram_url: b.instagram_url,
            vk_url: b.vk_url,
            telegram_url: b.telegram_url,
            yandex_url: b.yandex_url
          },
          lock: "FOR UPDATE"
        )
      )

  def any_branch?(org), do: Repo.exists?(from(b in Branch, where: b.organization_id == ^org))

  def managed?(org),
    do:
      Repo.exists?(
        from(p in "organization_profiles",
          where: p.organization_id == ^org and not is_nil(p.setup_owner_id)
        ),
        prefix: "public"
      )

  def company_directory,
    do:
      from(o in Organization,
        select:
          map(o, [
            :id,
            :name,
            :booking_english,
            :translations,
            :slug,
            :mode,
            :role_policies,
            :catalog_public,
            :enabled_blocks
          ])
      )

  def scoped_branches(member), do: Access.restrict_branches(Branch, member)

  def schedule_locations(org), do: from(b in Branch, where: b.organization_id == ^org)

  def branch_directory,
    do: from(b in Branch, select: map(b, [:id, :name, :organization_id, :time_zone]))

  def booking_location(org, id, lock?) do
    query =
      from(b in Branch,
        where: b.organization_id == ^org and b.id == ^id,
        join: o in Organization,
        prefix: "public",
        on: o.id == b.organization_id,
        select: %{
          id: b.id,
          name: b.name,
          translations: b.translations,
          phone: b.phone,
          address: b.address,
          booking_visible: b.booking_visible,
          company: map(o, [:id, :slug, :name, :catalog_public])
        }
      )

    Repo.one!(
      if lock?,
        do: from([b, _] in query, lock: fragment("FOR NO KEY UPDATE OF ?", b)),
        else: query
    )
  end

  def set_booking_visibility(org, id, visible) do
    {1, _} =
      Repo.update_all(from(b in Branch, where: b.organization_id == ^org and b.id == ^id),
        set: [booking_visible: visible, updated_at: DateTime.utc_now()]
      )

    :ok
  end

  def bookable_branches, do: Branch.visible_for_booking(Branch)
  def branch(id), do: Repo.get(Branch, id)
  def branch!(id), do: Repo.get!(Branch, id)
  def branch_with_creation_key(_, nil), do: nil

  def branch_with_creation_key(org, key) do
    Repo.one(
      from(b in Branch,
        where: b.organization_id == ^org and b.spaces_creation_key == ^key,
        select_merge: %{spaces_creation_fingerprint: b.spaces_creation_fingerprint}
      )
    )
  end

  def fingerprint(fields),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(fields, [:deterministic]))

  def public_organization(slug) when is_binary(slug) do
    query = from(c in Organization, select: %{id: c.id})
    Access.found(Repo.get_by(query, slug: Organization.normalize_slug(slug)))
  end

  def public_organization(_), do: {:error, :not_found}

  defdelegate allow_public(id), to: Ritmica.Access.Forms

  def schedule_branch(scope, organization_id, id, mode, opts)

  def schedule_branch(scope, organization_id, id, mode, opts) when is_integer(id) do
    query =
      case scope do
        %Access{} -> scoped_branches(scope)
        _ -> from(b in Branch, where: b.organization_id == ^organization_id)
      end

    query =
      if scope in [:public, :classic, :guest] or match?({:customer, _}, scope),
        do: Branch.visible_for_booking(query),
        else: query

    query = from(b in with_schedule_mode(query), where: b.id == ^id)
    {journal, opts} = Keyword.pop(opts, :journal, false)

    query =
      if journal do
        table = (Repo.organization_prefix() || "public") <> ".journal_windows"

        from(b in query,
          select_merge: %{
            journal_windows_installed: fragment("to_regclass(?) IS NOT NULL", ^table)
          }
        )
      else
        query
      end

    query =
      case mode do
        :read -> from(b in query, lock: fragment("FOR SHARE OF ?", b))
        :write -> from(b in query, lock: fragment("FOR NO KEY UPDATE OF ?", b))
      end

    Access.found(Repo.one(query, opts))
  end

  def schedule_branch(_, _, _, _, _), do: {:error, :not_found}

  def with_schedule_mode(query) do
    from(b in query,
      left_join: profile in "organization_profiles",
      prefix: "public",
      on: profile.organization_id == b.organization_id and not is_nil(profile.setup_owner_id),
      left_join: org in Organization,
      prefix: "public",
      on: org.id == profile.organization_id,
      select_merge: %{
        schedule_mode: org.mode,
        opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)
      }
    )
  end

  # Called inside the resolved organization's scope, with IDs from permitted offers only.
  def booking_card(org, branch) do
    Repo.one(
      from(b in Branch,
        left_join: profile in "organization_profiles",
        prefix: "public",
        on: profile.organization_id == b.organization_id,
        where: b.id == ^branch and b.organization_id == ^org,
        select: %{
          phone: b.phone,
          has_logo: fragment("? LIKE 'data:image/%'", coalesce(b.logo_data, profile.logo_url)),
          has_location_logo: not is_nil(b.logo_data),
          links: %{
            instagram: b.instagram_url,
            vk: b.vk_url,
            telegram: b.telegram_url,
            yandex: b.yandex_url
          }
        }
      )
    )
  end

  def public_works(org, branch, key, allowed) do
    photos =
      Repo.one(
        from(b in Branch,
          where: b.id == ^branch and b.organization_id == ^org,
          select:
            fragment(
              """
              (SELECT jsonb_agg(jsonb_build_object(
                'id', coalesce(item->>'id', 'legacy-' || md5(item->>'data')),
                'author', item->>'author'
              ) ORDER BY ord) FROM jsonb_array_elements(? -> ?::text) WITH ORDINALITY AS p(item,ord))
              """,
              b.works,
              ^key
            )
        )
      )

    for item <- photos || [],
        is_nil(item["author"]) or item["author"] in allowed,
        do: Map.take(item, ["id"])
  end

  def public_gallery_asset(org, branch, group, id, key, directions?) do
    Repo.one(
      from(b in Branch,
        where: b.id == ^branch and b.organization_id == ^org,
        inner_lateral_join:
          photo in fragment(
            """
            SELECT item FROM jsonb_array_elements(
              CASE WHEN ?::text IS NULL THEN ? ELSE ? -> ?::text END
            ) AS photo(item)
            WHERE coalesce(item->>'id', 'legacy-' || md5(item->>'data')) = ?
              AND (? OR item->>'purpose' IS DISTINCT FROM 'directions')
              AND (item->>'author' IS NULL OR item->>'author' = ?)
            LIMIT 1
            """,
            ^group,
            b.media,
            b.works,
            ^group,
            ^id,
            ^directions?,
            ^group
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
            "CASE WHEN NOT jsonb_exists(?, 'large') AND jsonb_typeof(? -> 'crop') = 'object' THEN ? ->> 'original' END",
            photo.item,
            photo.item,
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

  def public_avatar_asset(org, branch) do
    Repo.one(
      from(b in Branch,
        left_join: profile in "organization_profiles",
        prefix: "public",
        on: profile.organization_id == b.organization_id,
        where: b.id == ^branch and b.organization_id == ^org,
        select: coalesce(b.logo_data, profile.logo_url)
      ),
      log: false
    )
  end

  def catalog_branches(prefix) do
    from(b in Branch,
      prefix: ^prefix,
      left_join: mp in "branch_map_previews",
      prefix: ^prefix,
      on:
        mp.branch_id == b.id and
          mp.point == fragment("nullif(to_jsonb(?) -> 'map_point', 'null'::jsonb) - 'source'", b) and
          fragment("? ->> 'address' = ?", mp.point, b.address),
      select: %{
        id: b.id,
        organization_id: b.organization_id,
        name: b.name,
        translations: b.translations,
        time_zone: b.time_zone,
        address: b.address,
        booking_horizon_days: b.booking_horizon_days,
        cancellation_notice_minutes: b.cancellation_notice_minutes,
        landmarks: fragment("to_jsonb(?) ->> 'landmarks'", b),
        directions: fragment("to_jsonb(?) ->> 'directions'", b),
        map_point:
          fragment("nullif(to_jsonb(?) -> 'map_point','null'::jsonb) - 'source' - 'address'", b),
        has_map_preview: not is_nil(mp.branch_id),
        map_url: fragment("to_jsonb(?) ->> 'map_url'", b),
        media:
          fragment(
            """
            (SELECT coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
              'id', coalesce(item->>'id', 'legacy-' || md5(item->>'data')),
              'purpose', item->'purpose'
            )) ORDER BY ord), '[]'::jsonb) FROM jsonb_array_elements(?) WITH ORDINALITY AS p(item,ord))
            """,
            b.media
          ),
        description: b.description
      }
    )
  end

  def public_map_preview(org, branch, %{"confirmed" => true} = point) do
    Ritmica.OrganizationStorage.run(org, fn ->
      query =
        Branch
        |> Branch.visible_for_booking()
        |> join(:inner, [b], mp in "branch_map_previews", on: mp.branch_id == b.id)
        |> where([b, _], b.organization_id == ^org and b.id == ^branch)
        |> where(
          [b, mp],
          mp.point == fragment("nullif(to_jsonb(?) -> 'map_point', 'null'::jsonb) - 'source'", b) and
            fragment(
              "? - 'address' = ? AND ? ->> 'address' = ?",
              mp.point,
              type(^point, :map),
              mp.point,
              b.address
            )
        )
        |> select([_, mp], %{webp: mp.webp, version: type(mp.storage_version, :binary_id)})

      case Repo.one(query) do
        %{webp: bytes} when is_binary(bytes) ->
          {:ok, {:webp, bytes}}

        %{version: version} when is_binary(version) ->
          {:ok, {:stored_webp, {org, branch, version}}}

        _ ->
          {:error, :not_found}
      end
    end)
  end

  def save_map_preview(%Branch{} = branch, previous, preview, version) do
    prefix = Ecto.get_meta(branch, :prefix)
    point = preview_point(branch.map_point)
    row = from(mp in "branch_map_previews", where: mp.branch_id == ^branch.id)

    cond do
      point && is_binary(preview) ->
        old_version = find_preview_version(row, prefix)

        Repo.insert_all(
          "branch_map_previews",
          [
            %{
              branch_id: branch.id,
              point: point,
              webp: preview,
              storage_version: dump_version(version)
            }
          ],
          prefix: prefix,
          conflict_target: :branch_id,
          on_conflict: {:replace, [:point, :webp, :storage_version]},
          log: false
        )

        {:ok, old_version}

      point != preview_point(previous) ->
        old_version = find_preview_version(row, prefix)
        Repo.delete_all(row, prefix: prefix)
        {:ok, old_version}

      true ->
        {:ok, nil}
    end
  end

  def pending_map_preview({org, branch, version}) do
    Ritmica.OrganizationStorage.run(org, fn ->
      query = from(mp in preview_version(org, branch, version), select: %{webp: mp.webp})
      {:ok, Repo.one(query)}
    end)
  end

  def promote_map_preview({org, branch, version}, bytes) do
    Ritmica.OrganizationStorage.run(org, fn ->
      query =
        from(mp in preview_version(org, branch, version), where: mp.webp == type(^bytes, :binary))

      {updated, _} = Repo.update_all(query, set: [webp: nil])
      {:ok, updated}
    end)
  end

  defp preview_version(org, branch, version) do
    from(mp in "branch_map_previews",
      join: b in Branch,
      on: b.id == mp.branch_id,
      where: b.id == ^branch and b.organization_id == ^org,
      where: mp.storage_version == type(^version, :binary_id)
    )
  end

  defp find_preview_version(row, prefix),
    do: Repo.one(from(mp in row, select: type(mp.storage_version, :binary_id)), prefix: prefix)

  defp dump_version(nil), do: nil
  defp dump_version(version), do: Ecto.UUID.dump!(version)

  defp preview_point(%{"confirmed" => true} = point), do: Map.delete(point, "source")
  defp preview_point(_), do: nil

  def lock_company(id) when is_integer(id),
    do:
      Access.found(
        Repo.one(from(o in Organization, where: o.id == ^id, lock: "FOR NO KEY UPDATE"))
      )

  def lock_company(_), do: {:error, :not_found}

  def publication_company(id), do: Repo.get(Organization, id)

  def set_primary_form(id, form_id) do
    with {:ok, company} <- Access.found(publication_company(id)),
         do: Repo.update(Ecto.Changeset.change(company, primary_form_id: form_id))
  end
end
