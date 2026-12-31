defmodule Ritmica.Scheduling.BranchDay do
  @moduledoc "Individual visits for the branch administrator's current working day."
  import Ecto.Query
  require Ritmica.VisitFacts

  alias Ritmica.{Access, Repo, VisitFacts}
  alias Ritmica.Scheduling.ReportFacts
  alias Ritmica.Scheduling.Directory.{Performer, Service}
  alias Ritmica.Scheduling.Directory.Customer
  alias Ritmica.Scheduling.Calendar

  @preview_size 6

  def read(actor, org, branch_id, block, now) when block in [:metrics, :visits] do
    Access.run(actor, org, :journal, fn member ->
      with true <- member.role in [:owner, :admin],
           {:ok, branch} <- Access.branch(member, branch_id) do
        day = Calendar.local_date(now, branch)
        {left, right} = Calendar.bounds(day, branch)

        visits =
          branch
          |> ReportFacts.cohort(left, right)
          |> VisitFacts.counted()
          |> where([b], is_nil(b.session_id) and b.status != :cancelled)

        {:ok, read_block(block, visits, now)}
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  defp read_block(:metrics, visits, now) do
    Repo.one(
      from(b in visits,
        select: %{
          total: count(b.id),
          upcoming:
            filter(
              count(b.id),
              b.status == :confirmed and b.starts_at > ^now
            ),
          arrived: filter(count(b.id), VisitFacts.credited(b, ^now)),
          absent: filter(count(b.id), b.status == :no_show),
          pending:
            filter(
              count(b.id),
              b.status == :confirmed and b.starts_at <= ^now and b.ends_at > ^now
            )
        }
      )
    )
  end

  defp read_block(:visits, visits, now) do
    preview =
      from(b in visits,
        join: c in Customer,
        on: c.id == b.customer_id and c.organization_id == b.organization_id,
        join: s in Service,
        on: s.id == b.service_id and s.organization_id == b.organization_id,
        join: p in Performer,
        on: p.id == b.performer_id and p.organization_id == b.organization_id,
        left_join: space in Ritmica.Scheduling.Directory.Space,
        on:
          space.id == b.space_id and space.organization_id == b.organization_id and
            space.branch_id == b.branch_id,
        where: b.status == :confirmed and b.ends_at > ^now,
        order_by: [asc: b.starts_at, asc: b.id],
        limit: @preview_size,
        select: %{
          id: b.id,
          starts_at: b.starts_at,
          ends_at: b.ends_at,
          attendance: b.attendance,
          customer: c.name,
          customer_id: c.id,
          service: s.name,
          service_id: s.id,
          performer: p.name,
          room: space.name,
          performer_id: p.id
        }
      )

    %{
      pending: Repo.all(from(b in preview, where: b.starts_at <= ^now)),
      upcoming: Repo.all(from(b in preview, where: b.starts_at > ^now))
    }
  end
end
