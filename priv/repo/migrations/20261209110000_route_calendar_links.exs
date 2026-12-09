defmodule Ritmica.Repo.Migrations.RouteCalendarLinks do
  use Ecto.Migration

  def up do
    execute("LOCK TABLE public.calendar_links IN SHARE ROW EXCLUSIVE MODE")

    execute("""
    CREATE TABLE platform.calendar_link_routes (
      organization_id bigint NOT NULL REFERENCES platform.organization_routes(organization_id)
        ON DELETE CASCADE,
      link_id bigint NOT NULL,
      token_hash bytea NOT NULL UNIQUE,
      qualify_uids boolean NOT NULL,
      PRIMARY KEY (organization_id, link_id)
    )
    """)

    execute("""
    INSERT INTO platform.calendar_link_routes (organization_id, link_id, token_hash, qualify_uids)
    SELECT organization_id, id, token_hash, false FROM public.calendar_links
    """)

    flush()
    runtime_role = System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(COALESCE($1, current_user))", [runtime_role])

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON platform.calendar_link_routes TO #{role}")
  end

  def down do
    execute("DROP TABLE platform.calendar_link_routes")
  end
end
