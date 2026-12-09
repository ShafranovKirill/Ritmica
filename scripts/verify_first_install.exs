alias Ritmica.{Identity, OrganizationMigrator, OrganizationStorage, Repo, SiteAddresses}
alias Ritmica.Organizations.Onboarding

Application.load(:ritmica)

Application.put_env(
  :ritmica,
  Oban,
  Keyword.merge(Application.fetch_env!(:ritmica, Oban), queues: false, plugins: false)
)

{:ok, _} = Application.ensure_all_started(:ritmica)
:ok = Ritmica.readiness()

[[0]] = Repo.query!("SELECT count(*) FROM public.organizations").rows
{:ok, operator} = Identity.provision_operator("First install check")
target = OrganizationMigrator.target()

for label <- ["first-studio", "second-studio"] do
  {:ok, draft} = Onboarding.start(operator.id)

  {:ok, draft} =
    Onboarding.save_wizard(operator.id, draft.id, draft.revision, 1, :next, %{
      "name" => label,
      "contact_name" => "Demo contact",
      "email" => "contact@example.test"
    })

  {:ok, draft} =
    Onboarding.save_wizard(operator.id, draft.id, draft.revision, 2, :next, %{
      "branch_name" => "Main",
      "time_zone" => "Europe/Moscow",
      "owner_name" => "Demo owner",
      "owner_email" => "#{label}@example.test"
    })

  complete = fn ->
    Onboarding.finish_wizard(
      operator.id,
      draft.id,
      draft.revision,
      %{"subdomain" => label},
      "First install test password"
    )
  end

  {:ok, %{organization_id: org, branch_id: 1, host: host} = result} = complete.()
  {:ok, ^result} = complete.()
  %{permanent: true, host: ^host} = SiteAddresses.permanent(org)
  true = String.starts_with?(host, label <> ".")

  prefix = OrganizationStorage.studio_prefix(org)
  [[1, "Main"]] = Repo.query!("SELECT id, name FROM #{prefix}.branches").rows

  [["studio", ^target]] =
    Repo.query!(
      "SELECT source, schema_version FROM platform.organization_routes WHERE organization_id = $1",
      [org]
    ).rows

  IO.inspect(%{prefix: prefix, first_branch_id: 1, schema_version: target, address: host})
end

[[0, nil]] =
  Repo.query!("""
  SELECT (SELECT count(*) FROM public.branches),
         to_regclass('platform.organization_transfers')::text
  """).rows

IO.puts("Ready. Two separate studio schemas and one completed onboarding per studio.")
