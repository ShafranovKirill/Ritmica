defmodule Ritmica.Scheduling.JournalSync do
  @moduledoc "Visit subscriptions and group revisions shared by journal readers and writers."

  def visit_topic(org, id), do: "staff:visit:#{org}:#{id}"

  def session_revision(session, rows),
    do: {session.updated_at, Enum.map(rows, &{&1.id, &1.revision})}

  def visible_personal_window?(row, branch, now, spaces_mode) do
    row.remaining == 1 && !row.session.cancelled_at &&
      (spaces_mode ||
         (is_nil(row.session.attendance_closed_at) &&
            Ritmica.Scheduling.Calendar.in_booking_window?(row.session.starts_at, branch, now)))
  end
end
