defmodule Ritmica.ReservationFacts.Booking do
  @moduledoc "Read-only projection for joins in the current organization route."
  use Ecto.Schema
  @statuses [:confirmed, :cancelled, :completed, :no_show]
  schema "bookings" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:performer_id, :id)
    field(:space_id, :id)
    field(:occupancy_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:session_id, :id)
    field(:status, Ecto.Enum, values: @statuses, default: :confirmed)
    field(:seats, :integer, default: 1)
    field(:payment_hold, :boolean, default: false)
    field(:attendance_changed_at, :utc_datetime_usec)
    field(:attendance, Ecto.Enum, values: [:waiting, :acknowledged, :arrived], default: :waiting)
  end
end

defmodule Ritmica.ReservationFacts.Session do
  @moduledoc "Read-only projection for joins in the current organization route."
  use Ecto.Schema

  schema "class_sessions" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:performer_id, :id)
    field(:space_id, :id)
    field(:occupancy_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:capacity, :integer)
    field(:cancelled_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.ReservationFacts.BookingReservations do
  @moduledoc "Read-only projection for joins in the current organization route."
  use Ecto.Schema

  schema "booking_reservations" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:space_id, :id)
    field(:occupancy_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:cancelled_at, :utc_datetime_usec)
    field(:converted_booking_id, :id)
  end
end

defmodule Ritmica.ReservationFacts.Occupancy do
  @moduledoc "Read-only projection for joins in the current organization route."
  use Ecto.Schema

  schema "performer_occupancies" do
    field(:organization_id, :id)
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:active, :boolean, default: true)
  end
end

defmodule Ritmica.ReservationFacts do
  @moduledoc "Read contracts for assignment changes and staff history in an authorized route."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.ReservationFacts.{Booking, Session}

  def performer_visits(org, ids, person_id) do
    from(v in Booking,
      left_join: g in Session,
      on: g.id == v.session_id,
      where:
        v.organization_id == ^org and v.branch_id in ^ids and
          coalesce(g.performer_id, v.performer_id) == ^person_id,
      select:
        map(v, [
          :id,
          :branch_id,
          :service_id,
          :starts_at,
          :ends_at,
          :session_id,
          :attendance_changed_at,
          :attendance,
          :status,
          :payment_hold
        ])
    )
  end

  def used_elsewhere?(id, branch, now) do
    Repo.exists?(
      from(session in Ritmica.ReservationFacts.Session,
        where:
          session.service_id == ^id and session.branch_id != ^branch and
            is_nil(session.cancelled_at) and session.ends_at > ^now
      )
    ) or
      Repo.exists?(
        from(booking in Ritmica.ReservationFacts.Booking,
          where:
            booking.service_id == ^id and booking.branch_id != ^branch and
              booking.ends_at > ^now
        )
      )
  end

  def upcoming(_, _, _, []), do: []

  def upcoming(org, key, id, branches) do
    now = DateTime.utc_now()

    visits =
      from(b in Booking,
        where: is_nil(b.session_id),
        where: b.status == :confirmed,
        select: %{type: :visit, id: b.id, branch_id: b.branch_id, starts_at: b.starts_at}
      )

    sessions =
      from(s in Session,
        where: is_nil(s.cancelled_at),
        select: %{type: :session, id: s.id, branch_id: s.branch_id, starts_at: s.starts_at}
      )

    for query <- [visits, sessions],
        row <-
          Repo.all(
            from(r in query,
              where:
                r.organization_id == ^org and field(r, ^key) == ^id and
                  r.branch_id in ^branches and r.starts_at >= ^now,
              order_by: [r.starts_at, r.id]
            )
          ),
        do: row
  end
end
