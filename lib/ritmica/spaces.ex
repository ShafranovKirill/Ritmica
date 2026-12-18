defmodule Ritmica.Spaces do
  @moduledoc "Branch space settings and service assignments in the organization's storage."
  import Ecto.Query

  alias Ritmica.{Access, OrganizationStorage, Repo}
  alias Ritmica.Organizations.Branch
  alias Ritmica.Spaces.{Assignments, Closure, Service, Settings, Space}

  def default_attrs do
    %{
      "name" => "Основной зал",
      "color" => "#5177a4",
      "mode" => "exclusive",
      "service_mode" => "all",
      "hours_mode" => "branch"
    }
  end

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

  @doc false
  def settings(org, branch, opts) do
    rows = query(org, [branch])
    rows = if opts[:include_archived], do: rows, else: where(rows, [s], is_nil(s.archived_at))

    rows =
      if opts[:availability],
        do:
          select(
            rows,
            [s],
            struct(s, [
              :id,
              :branch_id,
              :organization_id,
              :name,
              :color,
              :mode,
              :capacity,
              :service_mode,
              :weekly_hours,
              :hours_mode,
              :archived_at
            ])
          ),
        else: rows

    spaces = rows |> order_by([s], [s.position, s.id]) |> Repo.all()
    service_ids = links(org, [branch])

    closures =
      Repo.all(
        from(c in Closure,
          where: c.organization_id == ^org and c.branch_id == ^branch,
          order_by: [c.starts_at, c.id]
        )
      )
      |> Enum.group_by(& &1.space_id)

    Enum.map(spaces, fn space ->
      %{
        space
        | closures: Map.get(closures, space.id, []),
          service_ids: Map.get(service_ids, space.id, [])
      }
    end)
  end

  @doc false
  def put_settings(actor, branch, drafts, opts \\ []),
    do: Settings.save(actor, branch, drafts, opts)

  defdelegate service_options(org, branches, service_id \\ nil), to: Assignments
  defdelegate assign_service(org, service_id, branches, selections, actor), to: Assignments

  @doc false
  def query(org, branches) do
    from(s in Space, where: s.organization_id == ^org and s.branch_id in ^branches)
  end

  @doc false
  def links(org, branches) do
    from(s in Service,
      where: s.organization_id == ^org and s.branch_id in ^branches,
      order_by: s.service_id
    )
    |> Repo.all()
    |> Enum.group_by(& &1.space_id, & &1.service_id)
  end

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

  @doc false
  def available_services(org, branches) do
    Repo.all(
      from(s in "service_branches",
        where: s.organization_id == ^org and s.branch_id in ^branches and s.active == true,
        select: {s.branch_id, s.service_id}
      )
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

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
