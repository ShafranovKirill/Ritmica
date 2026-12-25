defmodule Ritmica.Repo.Migrations.CopyBookingCoversToLocationGalleries do
  use Ecto.Migration

  def up do
    each_gallery("""
    WITH scoped AS (
      SELECT b.id AS branch, p.id AS form, v.content,
        count(*) OVER (PARTITION BY b.id) AS forms
      FROM %1$I.branches b
      JOIN public.organizations o ON o.id = b.organization_id
      JOIN %1$I.publications p ON p.organization_id = b.organization_id
      JOIN %1$I.publication_versions v
        ON v.id = p.version_id AND v.organization_id = p.organization_id AND v.form_id = p.id
      WHERE p.archived_at IS NULL
        AND o.catalog_public AND 'online_booking' = ANY(o.enabled_blocks)
        AND coalesce((to_jsonb(b) ->> 'booking_visible')::boolean, true)
        AND jsonb_array_length(b.media) < 12
        AND (v.content->'branch_ids' = jsonb_build_array(b.id)
          OR (p.legacy AND coalesce(v.content->'branch_ids', '[]'::jsonb) = '[]'::jsonb
            AND NOT EXISTS (SELECT 1 FROM %1$I.branches other
              WHERE other.organization_id = b.organization_id AND other.id <> b.id)))
    ), cover AS (
      SELECT s.branch, m.original, m.small, m.large,
        CASE
          WHEN substring(original from 1 for 8) = decode('89504e470d0a1a0a', 'hex') THEN 'image/png'
          WHEN substring(original from 1 for 3) = decode('ffd8ff', 'hex') THEN 'image/jpeg'
          WHEN substring(original from 1 for 4) = convert_to('RIFF', 'UTF8')
            AND substring(original from 9 for 4) = convert_to('WEBP', 'UTF8') THEN 'image/webp'
        END AS original_type
      FROM scoped s
      JOIN %1$I.booking_media m ON m.form_id = s.form AND m.id::text = coalesce(
        s.content #>> '{theme,media,cover,id}',
        CASE WHEN s.content #>> '{theme,background_mode}' IS DISTINCT FROM 'color'
          THEN s.content #>> '{theme,media,background,id}' END
      )
      WHERE s.forms = 1 AND m.kind IN ('cover', 'background') AND octet_length(m.large) > 0
    ), photos AS (
      SELECT branch, jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
        'id', gen_random_uuid(), 'purpose', 'gallery', 'legacy_cover', true, 'type', 'image/webp',
        'data', 'data:image/webp;base64,' || replace(encode(large, 'base64'), chr(10), ''),
        'thumb', CASE WHEN octet_length(small) > 0
          THEN 'data:image/webp;base64,' || replace(encode(small, 'base64'), chr(10), '') END,
        'original', 'data:' || original_type || ';base64,' || replace(encode(original, 'base64'), chr(10), '')
      ))) AS items
      FROM cover
    )
    UPDATE %1$I.branches b SET media = b.media || photos.items
    FROM photos WHERE b.id = photos.branch
    """)
  end

  def down do
    each_gallery("""
    UPDATE %1$I.branches b SET media = (
      SELECT coalesce(jsonb_agg(item ORDER BY ord), '[]'::jsonb)
      FROM jsonb_array_elements(b.media) WITH ORDINALITY AS photos(item, ord)
      WHERE item->'legacy_cover' IS DISTINCT FROM 'true'::jsonb
    )
    WHERE b.media @> '[{"legacy_cover": true}]'::jsonb
    """)
  end

  # Copy only active public assets. Historical versions and unpublished originals
  # remain in booking_media. Recropping or saving an imported photo adopts the copy
  # as a regular gallery item, so rolling back the migration preserves owner edits.
  defp each_gallery(command) do
    execute("""
    DO $gallery$
    DECLARE
      studio text;
    BEGIN
      PERFORM 1 FROM platform.organization_routes ORDER BY organization_id FOR UPDATE;
      FOR studio IN SELECT 'public' UNION ALL
        SELECT 'org_' || organization_id FROM platform.organization_routes WHERE schema_version >= 25
      LOOP
        IF to_regclass(format('%I.booking_media', studio)) IS NOT NULL
          AND to_regclass(format('%I.publication_versions', studio)) IS NOT NULL
          AND to_regclass(format('%I.publications', studio)) IS NOT NULL
          AND EXISTS (SELECT 1 FROM pg_attribute
          WHERE attrelid = to_regclass(format('%I.branches', studio))
            AND attname = 'media' AND NOT attisdropped) THEN
          EXECUTE format($copy$#{command}$copy$, studio);
        END IF;
      END LOOP;
    END
    $gallery$
    """)
  end
end
