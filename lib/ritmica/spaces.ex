defmodule Ritmica.Spaces do
  @moduledoc "Branch space settings and service assignments in the organization's storage."
  import Ecto.Query

  alias Ritmica.{Access, OrganizationStorage, Repo}
  alias Ritmica.Organizations.Branch
  alias Ritmica.Spaces.{Assignments, Directory, Settings}

  defdelegate default_attrs(), to: Directory

  def list_spaces(actor, org, branch, opts \\ []) do
    Ritmica.Access.for_account(
      actor,
      org,
      if(opts[:include_archived], do: :branch_settings, else: :member),
      fn context, member ->
        prefix = OrganizationStorage.prefix(context)

        actions =
          if opts[:include_archived],
            do: [:branch_settings],
            else: [:edit_branch, :schedule, :book, :journal]

        with true <-
               Enum.any?(actions, &match?({:ok, _}, Access.authorize(actor, org, &1, prefix))),
             {:ok, _} <- Access.branch(member, branch, prefix: prefix) do
          Repo.with_organization(context, fn ->
            {:ok, settings(org, branch, include_archived: opts[:include_archived])}
          end)
        else
          false -> {:error, :forbidden}
          error -> error
        end
      end
    )
  end

  defdelegate settings(org, branch, opts), to: Directory

  @doc false
  def put_settings(actor, branch, drafts, opts \\ []),
    do: Settings.save(actor, branch, drafts, opts)

  defdelegate service_options(org, branches, service_id \\ nil), to: Assignments
  defdelegate assign_service(org, service_id, branches, selections, actor), to: Assignments

  defdelegate query(org, branches), to: Directory
  defdelegate links(org, branches), to: Directory

  @doc false
  def active_counts(org, branch_ids, opts) do
    from(s in query(org, branch_ids),
      where: is_nil(s.archived_at),
      group_by: s.branch_id,
      select: {s.branch_id, count(s.id)}
    )
    |> Repo.all(opts)
    |> Map.new()
  end

  @doc false
  def lock_branches(org, branches) do
    ids =
      Repo.all(
        from(b in Branch,
          where: b.organization_id == ^org and b.id in ^branches,
          order_by: b.id,
          lock: "FOR NO KEY UPDATE",
          select: b.id
        )
      )

    if ids == Enum.sort(Enum.uniq(branches)), do: :ok, else: {:error, :not_found}
  end

  defdelegate available_services(org, branches), to: Directory

  def check_availability(org, rows, opts),
    do: OrganizationStorage.run(org, fn -> Ritmica.Spaces.Availability.check(org, rows, opts) end)

  def availability_report(org, rows),
    do:
      OrganizationStorage.run(org, fn -> {:ok, Ritmica.Spaces.Availability.report(org, rows)} end)

  defdelegate reservations(org, branches, left, right), to: Ritmica.Spaces.Availability

  defdelegate check(org, rows, opts), to: Ritmica.Spaces.Availability
  defdelegate report(org, rows, opts), to: Ritmica.Spaces.Availability
  defdelegate decorate(rows), to: Ritmica.Spaces.Availability
  defdelegate validate_settings(org, ids, service), to: Ritmica.Spaces.Availability
end
