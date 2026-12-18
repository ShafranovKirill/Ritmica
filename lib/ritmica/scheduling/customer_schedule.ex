defmodule Ritmica.Scheduling.CustomerSchedule do
  @moduledoc "Published slots, group selections and the signed-in customer’s own visits."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Scheduling.{Booking, BookingWeek, BookingReceipt, Journal, Series}
  alias Ritmica.Scheduling.Session, as: ClassSession
  alias Ritmica.Scheduling.CustomerSchedule.Service

  def week(org, branch, {service, person, week, day, time}, :classic),
    do: BookingWeek.read(org, branch, service, person, week, day, time)

  def week(org, branch, _, {:nearby, pairs}), do: BookingWeek.nearby(org, branch, pairs)

  def week(org, branch, {service, person, week, day, time}, {:individual, pairs}),
    do: BookingWeek.read_scoped(org, branch, service, person, week, day, time, :public, pairs)

  def receipt(org, ids) do
    {:receipt, ids, BookingReceipt.visits(org, ids)}
  end

  def history(scope, org, customer, branches) do
    case Journal.own_history(scope, org, customer) do
      {:ok, rows} ->
        if is_list(branches) and length(branches) == 1 do
          {:ok, Enum.filter(rows, &(&1.branch_id == hd(branches)))}
        else
          {:ok, rows}
        end

      error ->
        error
    end
  end

  def own_selection(org, customer, booking) do
    Repo.one(
      from(b in Booking,
        where:
          b.organization_id == ^org and b.id == ^booking and
            b.customer_id in subquery(Ritmica.Customers.person_ids(org, customer)),
        select: %{branch_id: b.branch_id, service_id: b.service_id}
      )
    )
  end

  defp groups(org, ids) do
    from(s in ClassSession,
      join: series in Series,
      on:
        series.id == s.series_id and series.organization_id == s.organization_id and
          series.kind == :group,
      where: s.organization_id == ^org and s.id in ^ids
    )
  end

  def group_rows(org, ids),
    do:
      Repo.all(
        from(s in groups(org, ids),
          select: map(s, [:id, :branch_id, :service_id, :performer_id, :starts_at])
        )
      )

  def all_groups?(org, ids), do: Repo.aggregate(groups(org, ids), :count) == length(ids)

  def service_accepts_pass?(org, requests) do
    sessions = for %{session_id: id} <- requests, do: id
    services = for %{service_id: id} <- requests, do: id

    session_services =
      from(s in ClassSession,
        where: s.organization_id == ^org and s.id in ^sessions,
        select: s.service_id
      )

    Repo.exists?(
      from(s in Service,
        where:
          s.organization_id == ^org and
            (s.pass_required or
               fragment(
                 "coalesce(to_jsonb(?) -> 'payment_modes' @> '[\"pass\"]'::jsonb,false)",
                 s
               )) and
            (s.id in ^services or s.id in subquery(session_services))
      )
    )
  end
end
