defmodule Ritmica.CRM.Funnel do
  @moduledoc "Cumulative milestones for customers of one branch. Never changes manual CRM stages."
  import Ecto.Query
  alias Ritmica.{Access, CRM, Repo, Reports}
  alias Ritmica.Scheduling.Journal

  @size 30

  def load(actor, org, branch, params) do
    Access.run_in_block(actor, org, :crm, :crm, fn member ->
      with {:ok, customers} <- CRM.audience(member, %{"branch_id" => branch}),
           {:ok, matches} <- matching_ids(member, params.name) do
        query = milestones(customers, member, branch)

        totals =
          Repo.one(
            from(c in query,
              select: %{
                "all" => count(c.id),
                "booked" => filter(count(c.id), c.bookings > 0),
                "visited" => filter(count(c.id), c.visits > 0),
                "repeat" => filter(count(c.id), c.visits > 1)
              }
            )
          )

        totals =
          Map.merge(totals, %{
            "unbooked" => totals["all"] - totals["booked"],
            "waiting" => totals["booked"] - totals["visited"],
            "once" => totals["visited"] - totals["repeat"]
          })

        stage = if Map.has_key?(totals, params.stage), do: params.stage, else: "all"
        selected = reached(query, stage)

        {filtered, total} =
          if matches do
            filtered = where(selected, [c], c.id in subquery(matches))
            {filtered, Repo.aggregate(filtered, :count)}
          else
            {selected, totals[stage]}
          end

        pages = max(1, ceil(total / @size))
        page = min(params.page, pages)

        rows =
          filtered
          |> order_by(^order(params.order))
          |> limit(@size)
          |> offset(^((page - 1) * @size))
          |> Repo.all()

        {:ok,
         %{
           totals: totals,
           total: total,
           stage: stage,
           rows: rows,
           pages: pages,
           page: page,
           active_passes: active_passes(member, customers, rows)
         }}
      end
    end)
  end

  defp matching_ids(_, name) when name in [nil, ""], do: {:ok, nil}

  defp matching_ids(member, name) do
    with {:ok, query} <- CRM.audience(member, %{"name" => name}) do
      {:ok, from(c in exclude(query, :order_by), select: c.id)}
    end
  end

  defp milestones(customers, member, branch) do
    now = DateTime.utc_now()

    bookings =
      from(b in Reports.counted(Journal.scoped_bookings(member)),
        where: b.branch_id == ^branch and b.status != :cancelled,
        group_by: b.customer_id,
        select: %{
          customer_id: b.customer_id,
          bookings: count(b.id),
          upcoming:
            filter(
              min(b.starts_at),
              b.starts_at > ^now and b.status == :confirmed and b.attendance != :arrived
            ),
          visits:
            filter(count(b.id), b.attendance == :arrived and b.status in [:confirmed, :completed])
        }
      )

    rows =
      from(c in exclude(customers, :order_by),
        left_join: b in subquery(bookings),
        on: b.customer_id == c.id,
        select: %{
          id: c.id,
          branch_id: c.branch_id,
          name: c.name,
          upcoming: b.upcoming,
          bookings: coalesce(b.bookings, 0),
          visits: coalesce(b.visits, 0)
        }
      )

    subquery(rows)
  end

  defp reached(q, "all"), do: q
  defp reached(q, "booked"), do: where(q, [c], c.bookings > 0)
  defp reached(q, "visited"), do: where(q, [c], c.visits > 0)
  defp reached(q, "repeat"), do: where(q, [c], c.visits > 1)
  defp reached(q, "unbooked"), do: where(q, [c], c.bookings == 0)
  defp reached(q, "waiting"), do: where(q, [c], c.bookings > 0 and c.visits == 0)
  defp reached(q, "once"), do: where(q, [c], c.visits == 1)

  defp order(:name), do: [asc: :name, asc: :id]
  defp order(:newest), do: [desc: :id]
  defp order(:id), do: [asc: :id]

  defp active_passes(member, customers, rows) do
    ids = Enum.map(rows, & &1.id)

    case CRM.AudienceFilters.apply(customers, member, "pass_status", "active") do
      {:ok, query} ->
        Repo.all(from(c in query, where: c.id in ^ids, select: c.id)) |> MapSet.new()

      {:error, :forbidden} ->
        nil
    end
  end
end
