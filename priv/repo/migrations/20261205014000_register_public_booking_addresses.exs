defmodule Ritmica.Repo.Migrations.RegisterPublicBookingAddresses do
  use Ecto.Migration

  def up do
    alter table(:organizations) do
      add :requested_site_slug, :string, size: 63
    end

    alter table(:site_addresses) do
      add :legacy_alias, :boolean, null: false, default: false
    end

    execute(fn ->
      domain = Application.get_env(:ritmica, :public_domain, "ritmica.local") |> String.downcase()
      base = Application.get_env(:ritmica, :public_base_url, "https://ritmica.local")

      repo().query!(
        """
        INSERT INTO site_addresses
          (organization_id, host, kind, legacy_alias, verification_token, inserted_at, updated_at)
        SELECT o.id, o.slug || '.' || $1, 'subdomain', true,
               gen_random_uuid()::text, now(), now()
        FROM organizations o
        JOIN publications p ON p.organization_id = o.id AND p.legacy AND p.slug = 'form'
        WHERE o.slug || '.' || $1 <> $2
          AND EXISTS (SELECT 1 FROM publication_versions v WHERE v.form_id = p.id)
        ON CONFLICT (host) DO NOTHING
        """,
        [domain, URI.parse(base).host |> String.downcase()]
      )
    end)
  end

  def down do
    execute("DELETE FROM site_addresses WHERE legacy_alias")

    alter table(:site_addresses) do
      remove :legacy_alias
    end

    alter table(:organizations) do
      remove :requested_site_slug
    end
  end
end
