defmodule Ritmica.Scheduling.ConfirmMove do
  @moduledoc false
  alias Ritmica.Access
  alias Ritmica.Bookings
  alias Ritmica.Scheduling.BookingEditor
  alias Ritmica.Scheduling.Groups

  def confirm(actor, org, %{session_id: id} = move) do
    Groups.change_session(
      actor,
      org,
      move.branch_id,
      id,
      move.starts_at,
      move.capacity,
      move.revision,
      move.kind,
      move.edits
    )
  end

  def confirm(actor, org, move) do
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      if member.role in [:owner, :admin] do
        confirm_booking(actor, org, move)
      else
        {:error, :forbidden}
      end
    end)
  end

  defp confirm_booking(actor, org, %{space_only?: true} = move) do
    BookingEditor.update(
      actor,
      org,
      move.key,
      move.id,
      move.revision,
      move.customer_id,
      move.request
    )
  end

  defp confirm_booking(actor, org, move),
    do: Bookings.staff_reschedule(actor, org, move.key, move.id, move.revision, move.request)
end
