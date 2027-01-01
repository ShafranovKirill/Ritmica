defmodule Ritmica.Scheduling.BookingReceipt do
  @moduledoc false

  import Ecto.Query

  alias Ritmica.Scheduling.BookingReceipt.{Performer, Service, Branch}
  alias Ritmica.Repo
  alias Ritmica.Scheduling.Booking

  # Call only with IDs returned by the booking command or a successful public payment.
  def visits(organization_id, ids) do
    Repo.all(
      from(b in Booking,
        join: branch in Branch,
        on: branch.id == b.branch_id and branch.organization_id == b.organization_id,
        join: service in Service,
        on: service.id == b.service_id and service.organization_id == b.organization_id,
        left_join: performer in Performer,
        on: performer.id == b.performer_id and performer.organization_id == b.organization_id,
        where:
          b.id in ^ids and b.organization_id == ^organization_id and not b.payment_hold and
            fragment("?->'booking_form' IS NOT NULL", b.terms),
        order_by: [b.starts_at, b.id],
        select: %{
          id: b.id,
          starts_at: b.starts_at,
          ends_at: b.ends_at,
          seats: b.seats,
          session_id: b.session_id,
          price_minor: b.price_minor,
          price_ceiling_minor: fragment("(?->>'price_ceiling_minor')::bigint", b.terms),
          currency: b.currency,
          service_name: coalesce(fragment("?->>'service_name'", b.terms), service.name),
          public_name: service.public_name,
          public_name_en: service.public_name_en,
          performer_name: coalesce(fragment("?->>'performer_name'", b.terms), performer.name),
          branch_name: branch.name,
          branch_address:
            fragment(
              "CASE WHEN ? #>> '{booking_form,address_visible}' = 'false' THEN NULL ELSE ? END",
              b.terms,
              branch.address
            ),
          time_zone: coalesce(fragment("?->'policy'->>'time_zone'", b.terms), branch.time_zone)
        }
      )
    )
    |> Ritmica.VisitData.Relations.rows(:receipt_visits, {:company, organization_id}, :booking)
  end
end
