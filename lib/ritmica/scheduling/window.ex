defmodule Ritmica.Scheduling.Window do
  @moduledoc "Manual changes to the working interval of a performer in one branch."
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.Repo

  schema "journal_windows" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:performer_id, :id)
    field(:kind, Ecto.Enum, values: [:open, :closed, :exact])
    field(:starts_at, :utc_datetime_usec)
    field(:ends_at, :utc_datetime_usec)
    field(:session_start, :utc_datetime_usec)
    field(:service_ids, {:array, :id})
    field(:series_key, Ecto.UUID)
    field(:revision, :integer, default: 1)
  end

  def overlapping(branch, performers, {left, right}) do
    query =
      from(w in __MODULE__,
        where:
          w.organization_id == ^branch.organization_id and w.branch_id == ^branch.id and
            w.starts_at < ^right and w.ends_at > ^left,
        order_by: [w.starts_at, w.id]
      )

    query =
      if performers == :all, do: query, else: where(query, [w], w.performer_id in ^performers)

    if installed?(branch), do: Repo.all(query, prefix: Ecto.get_meta(branch, :prefix)), else: []
  end

  # Old studio schemas can serve reads while the release migrator advances their histories.
  def installed?(branch) do
    case Ecto.get_meta(branch, :prefix) do
      "org_" <> _ = prefix ->
        Repo.query!("SELECT to_regclass($1) IS NOT NULL", [prefix <> ".journal_windows"]).rows ==
          [[true]]

      _ ->
        true
    end
  end

  def group_intervals(branch, {left, right}) do
    Repo.all(
      from(s in Ritmica.Scheduling.Session,
        join: o in Ritmica.Scheduling.Occupancy,
        on: s.occupancy_id == o.id,
        where:
          s.organization_id == ^branch.organization_id and s.branch_id == ^branch.id and
            is_nil(s.cancelled_at) and o.active and o.starts_at < ^right and o.ends_at > ^left,
        select: %{
          performer_id: o.performer_id,
          starts_at: o.starts_at,
          ends_at: o.ends_at,
          kind: :open
        }
      ),
      prefix: Ecto.get_meta(branch, :prefix)
    )
  end

  def exact_starts(windows, branch, day) do
    for %{kind: :exact, session_start: instant} <- windows,
        Ritmica.Scheduling.Calendar.local_date(instant, branch) == day,
        do: instant
  end

  def permits?(windows, service, starts, {left, right}) do
    Enum.all?(windows, fn window ->
      !DateTime.before?(window.starts_at, right) or !DateTime.after?(window.ends_at, left) or
        (window.kind != :closed and (is_nil(window.service_ids) or service in window.service_ids) and
           exact_fits?(window, starts, left, right))
    end)
  end

  defp exact_fits?(%{kind: :exact} = window, starts, left, right),
    do:
      DateTime.compare(window.session_start, starts) == :eq and
        !DateTime.before?(left, window.starts_at) and !DateTime.after?(right, window.ends_at)

  defp exact_fits?(_, _, _, _), do: true
end
