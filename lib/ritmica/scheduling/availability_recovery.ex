defmodule Ritmica.Scheduling.AvailabilityRecovery do
  @moduledoc false
  use Oban.Worker,
    queue: :availability,
    unique: [period: :infinity, states: [:available, :scheduled, :executing]]

  import Ecto.Query
  alias Ritmica.{OrganizationStorage, Repo}
  alias Ritmica.Scheduling.{AvailabilityBuild, AvailabilityScope, Calendar, Projection, Scope}

  @page 16
  @impl true
  def perform(%Oban.Job{args: %{"version" => 2, "after" => 0} = args}) when map_size(args) == 2 do
    upper =
      Repo.one(
        from(r in "organization_routes", prefix: "platform", select: max(r.organization_id))
      )

    page(0, upper || 0)
  end

  def perform(%Oban.Job{args: %{"version" => 2, "after" => cursor, "upper" => upper} = args})
      when map_size(args) == 3 and is_integer(upper) and upper in 1..9_223_372_036_854_775_807 and
             is_integer(cursor) and cursor > 0 and cursor < upper,
      do: page(cursor, upper)

  def perform(_), do: {:cancel, :unsupported_job}

  defp page(cursor, upper) do
    ids =
      Repo.all(
        from(r in "organization_routes",
          prefix: "platform",
          where: r.organization_id > ^cursor and r.organization_id <= ^upper,
          order_by: r.organization_id,
          limit: @page,
          select: r.organization_id
        )
      )

    if length(ids) == @page and List.last(ids) < upper do
      {:ok, _} = Oban.insert(new(%{version: 2, after: List.last(ids), upper: upper}))
    end

    failures = for org <- ids, {:error, _} <- [recover(org)], do: org
    if failures == [], do: :ok, else: {:error, :incomplete_coverage}
  end

  def recover(org) do
    OrganizationStorage.run(org, fn ->
      now = DateTime.utc_now()

      waiting =
        for schema <- [AvailabilityScope, AvailabilityBuild],
            row <-
              Repo.all(
                from(s in schema,
                  where:
                    s.organization_id == ^org and not is_nil(s.pending_since) and
                      (is_nil(s.claim_until) or s.claim_until <= ^now),
                  order_by: [s.pending_since, s.id],
                  limit: 7,
                  select: {s.branch_id, s.pending_since}
                )
              ),
            do: row

      waiting
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.each(&AvailabilityScope.signal(org, &1))

      oldest =
        for schema <- [AvailabilityScope, AvailabilityBuild],
            date =
              Repo.one(
                from(s in schema,
                  where: s.organization_id == ^org and not is_nil(s.pending_since),
                  select: min(s.pending_since)
                )
              ),
            do: date

      {:ok, Enum.min(oldest, DateTime, fn -> nil end)}
    end)
  rescue
    Postgrex.Error -> {:error, :unavailable}
  end

  # Explicit maintenance, independently of the recovery loop.
  def rotate(org) do
    OrganizationStorage.run(org, fn ->
      query =
        from(c in AvailabilityScope,
          where: c.organization_id == ^org and is_nil(c.branch_id) and is_nil(c.performer_id)
        )

      {count, _} = Repo.update_all(query, set: [generation: Ecto.UUID.generate()])
      {:ok, count}
    end)
  end

  def warm(org, branch, performer) do
    if Ritmica.Scheduling.AvailabilityRead.policy(org)[:warm] == false do
      {:error, :disabled}
    else
      warm_active(org, branch, performer)
    end
  end

  defp warm_active(org, branch, performer) do
    with {:ok, day} <-
           OrganizationStorage.run(org, fn ->
             with {:ok, b} <- Scope.branch(:system, org, branch, :read),
                  true <- Scope.assigned?(b, performer) do
               {:ok, Calendar.local_date(DateTime.utc_now(), b)}
             else
               _ -> {:error, :not_found}
             end
           end) do
      Enum.reduce_while(0..6, :ok, fn offset, _ ->
        case Projection.register_day(org, branch, performer, Date.add(day, offset)) do
          {:ok, _} -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  def prune(org) do
    OrganizationStorage.run(org, fn ->
      cutoff = Date.add(Date.utc_today(), -30)

      ids =
        Repo.all(
          from(d in AvailabilityBuild,
            where:
              d.organization_id == ^org and d.day < ^cutoff and is_nil(d.pending_since) and
                not is_nil(d.built_revision) and is_nil(d.projected_revision),
            order_by: d.id,
            limit: 7,
            lock: "FOR UPDATE SKIP LOCKED",
            select: d.id
          )
        )

      {count, _} =
        Repo.delete_all(
          from(d in AvailabilityBuild, where: d.id in ^ids and d.organization_id == ^org)
        )

      {:ok, count}
    end)
  end
end
