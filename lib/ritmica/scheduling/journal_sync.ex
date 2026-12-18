defmodule Ritmica.Scheduling.JournalSync do
  @moduledoc "Visit subscriptions and group revisions shared by journal readers and writers."

  def visit_topic(org, id), do: "staff:visit:#{org}:#{id}"

  def session_revision(session, rows),
    do: {session.updated_at, Enum.map(rows, &{&1.id, &1.revision})}
end
