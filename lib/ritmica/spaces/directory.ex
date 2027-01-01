defmodule Ritmica.Spaces.Directory do
  @moduledoc "Space settings and service bindings on the current organization route."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Spaces.{Closure, Service, Space}

  def default_attrs do
    %{
      "name" => "Основной зал",
      "color" => "#5177a4",
      "mode" => "exclusive",
      "service_mode" => "all",
      "hours_mode" => "branch"
    }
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

    service_ids =
      if opts[:compatibility_only] && Enum.all?(spaces, &(&1.service_mode == :all)),
        do: %{},
        else: links(org, [branch])

    closures =
      if opts[:skip_closures] do
        %{}
      else
        Repo.all(
          from(c in Closure,
            where: c.organization_id == ^org and c.branch_id == ^branch,
            order_by: [c.starts_at, c.id]
          )
        )
        |> Enum.group_by(& &1.space_id)
      end

    Enum.map(spaces, fn space ->
      %{
        space
        | closures: Map.get(closures, space.id, []),
          service_ids: Map.get(service_ids, space.id, [])
      }
    end)
  end

  @doc false
  def query(org, branches) do
    from(s in Space, where: s.organization_id == ^org and s.branch_id in ^branches)
  end

  @doc false
  def links(org, branches) do
    from(s in Service,
      where: s.organization_id == ^org and s.branch_id in ^branches,
      order_by: s.service_id,
      select: {s.space_id, s.service_id}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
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
end
