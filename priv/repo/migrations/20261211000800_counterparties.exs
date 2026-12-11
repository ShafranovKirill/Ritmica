defmodule Ritmica.Repo.Migrations.Counterparties do
  use Ecto.Migration

  def up do
    create table(:counterparties, primary_key: false) do
      add :account_id, references(:accounts), primary_key: true

      for field <- [
            :owner_kind,
            :legal_name,
            :country,
            :tax_id,
            :phone,
            :director_last_name,
            :director_first_name,
            :director_patronymic
          ],
          do: add(field, :text)
    end

    alter table(:organization_profiles) do
      add :counterparty_id, references(:counterparties, column: :account_id)
    end

    execute """
    INSERT INTO public.counterparties(account_id)
    SELECT DISTINCT account_id FROM public.memberships WHERE role='owner' AND revoked_at IS NULL
    """

    execute """
    UPDATE public.organization_profiles p SET counterparty_id=m.account_id
    FROM (SELECT organization_id,min(account_id) AS account_id FROM public.memberships
          WHERE role='owner' AND revoked_at IS NULL GROUP BY organization_id HAVING count(*)=1) m
    WHERE p.organization_id=m.organization_id
    """

    execute """
    UPDATE public.counterparties c SET owner_kind=p.owner_kind,country=p.country,tax_id=p.tax_id,
      legal_name=CASE WHEN p.owner_kind='legal_entity' THEN p.name END,
      director_last_name=coalesce(p.director_last_name,split_part(trim(p.director),' ',1)),
      director_first_name=coalesce(p.director_first_name,split_part(trim(p.director),' ',2)),
      director_patronymic=coalesce(p.director_patronymic,substring(trim(p.director) from '^[^ ]+ +[^ ]+ +(.+)$'))
    FROM public.organization_profiles p WHERE p.counterparty_id=c.account_id
      AND (SELECT count(*) FROM public.organization_profiles q WHERE q.counterparty_id=c.account_id)=1
    """

    execute """
    CREATE FUNCTION platform.register_counterparty() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      INSERT INTO public.counterparties(account_id) VALUES(NEW.account_id) ON CONFLICT DO NOTHING;
      RETURN NEW;
    END $$
    """

    execute """
    CREATE TRIGGER register_owner AFTER INSERT OR UPDATE OF role,revoked_at ON public.memberships
      FOR EACH ROW WHEN (NEW.role='owner' AND NEW.revoked_at IS NULL)
      EXECUTE FUNCTION platform.register_counterparty()
    """

    %{rows: [[role]]} =
      repo().query!("SELECT quote_ident(coalesce($1,current_user))", [
        System.get_env("RITMICA_DATABASE_RUNTIME_ROLE")
      ])

    execute("GRANT SELECT, INSERT, UPDATE ON public.counterparties TO #{role}")
  end
end
