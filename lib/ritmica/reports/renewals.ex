defmodule Ritmica.Reports.Renewals do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.Repo
  alias Ritmica.Reports.Directory.Organization
  alias Ritmica.Reports.Timeline

  def read(
        %{organization_scope: true, organization_id: org},
        branches,
        days,
        %{show_renewals: true} = filters
      ) do
    {left, right} = Ritmica.Reports.Summary.bounds(days, %{time_zone: "Etc/UTC"})
    tracking = Repo.get!(Organization, org).renewal_tracking_since
    sales = Ritmica.Payments.PassLedger.renewal_sales(org, branches, left, right, tracking)

    buckets =
      Repo.all(
        from(p in subquery(sales),
          group_by: [p.tracked, p.mature],
          select: {p.tracked, p.mature, count(), count(p.next_id)}
        )
      )

    summary =
      Enum.reduce(buckets, %{expired: 0, mature: 0, renewed: 0, waiting: 0, uncovered: 0}, fn
        {true, true, n, renewed}, acc ->
          %{acc | expired: acc.expired + n, mature: n, renewed: renewed}

        {true, false, n, _}, acc ->
          %{acc | expired: acc.expired + n, waiting: n}

        {false, _, n, _}, acc ->
          %{acc | expired: acc.expired + n, uncovered: acc.uncovered + n}
      end)

    {:ok,
     %{
       summary: summary,
       tracking: tracking,
       detail: if(filters[:detail] == :renewals, do: details(sales, filters))
     }}
  end

  def read(_, _, _, %{detail: :renewals}), do: {:error, :forbidden}
  def read(_, _, _, _), do: {:ok, nil}

  defp details(sales, filters) do
    query =
      from(p in subquery(sales), limit: ^Timeline.page_limit())
      |> Timeline.timeline(filters, :expires_at)

    {rows, next} = query |> Repo.all() |> Timeline.page(&{&1.expires_at, &1.id})
    %{rows: rows, next: next}
  end
end
