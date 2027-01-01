defmodule Ritmica.Scheduling.CalendarEvents do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Repo}
  alias Ritmica.Scheduling.{Booking, Journal, Scope, Session}
  alias Ritmica.Scheduling.Directory.Service

  def list(member, opts), do: appointments(member, opts) ++ classes(member, opts)

  defp appointments(member, opts) do
    eligible =
      from(b in Journal.scoped_bookings(member),
        where: is_nil(b.session_id) and b.status != :cancelled and not b.payment_hold,
        select: %{id: b.id, original_id: b.rescheduled_from_id, root: b.id, sequence: 0}
      )

    ancestors =
      from(a in "appointment_roots",
        join: b in Booking,
        on: b.id == a.original_id and b.organization_id == ^member.organization_id,
        select: %{
          id: a.id,
          original_id: b.rescheduled_from_id,
          root: b.id,
          sequence: a.sequence + 1
        }
      )

    lineage = union_all(eligible, ^ancestors)

    Repo.all(
      Booking
      |> recursive_ctes(true)
      |> with_cte("appointment_roots", as: ^lineage)
      |> join(:inner, [b], a in "appointment_roots", on: a.id == b.id and is_nil(a.original_id))
      |> select(
        [b, a],
        {type(a.root, :integer), type(a.sequence, :integer), b.starts_at, b.ends_at, b.updated_at,
         fragment("?->>'service_name'", b.terms)}
      ),
      opts
    )
    |> Ritmica.Visits.Relations.rows(
      :calendar_bookings,
      {:account, member.account_id},
      :booking,
      &elem(&1, 0)
    )
    |> Enum.map(fn {root, sequence, starts, ends, updated, title} ->
      {"booking-#{root}", sequence, starts, ends, updated, title}
    end)
  end

  defp classes(member, opts) do
    branches = from(b in Access.branches(member), select: b.id)
    performers = from(p in Scope.performers(member), select: p.id)

    Repo.all(
      from(s in Session,
        join: service in Service,
        on: service.id == s.service_id and service.organization_id == s.organization_id,
        where:
          s.organization_id == ^member.organization_id and is_nil(s.cancelled_at) and
            s.branch_id in subquery(branches) and s.performer_id in subquery(performers),
        select: {s.id, s.starts_at, s.ends_at, s.updated_at, service.name}
      ),
      opts
    )
    |> Ritmica.Visits.Relations.rows(
      :calendar_classes,
      {:account, member.account_id},
      :session,
      &elem(&1, 0)
    )
    |> Enum.map(fn {id, starts, ends, updated, title} ->
      {"session-#{id}", 0, starts, ends, updated, title}
    end)
  end
end
